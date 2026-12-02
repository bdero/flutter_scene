part of '_gpu.dart';

// Plain data shared by every web backend: descriptions of resources and
// state, holding no backend objects of their own.

/// An image owned by the host the engine runs in: a `dart:ui` `Image` under
/// Flutter, an `ImageBitmap` on a plain web page.
typedef HostImage = Object;

/// How [GpuHost.readImage] returns an image's pixels.
enum HostImageFormat {
  /// 8-bit RGBA with premultiplied alpha.
  rawRgba,

  /// 8-bit RGBA with straight alpha.
  rawStraightRgba,

  /// An encoded PNG file.
  png,
}

/// A reference to a byte range within a GPU-resident [DeviceBuffer].
class BufferView {
  BufferView(
    this.buffer, {
    required this.offsetInBytes,
    required this.lengthInBytes,
  });

  final DeviceBuffer buffer;
  final int offsetInBytes;
  final int lengthInBytes;

  /// The active backend's own form of this view, built on first bind.
  @internal
  Object? backendData;
}

/// A region of one mip level and slice of a [Texture], the destination of
/// [CommandBuffer.copyBufferToTexture]. A width or height of -1 spans the rest
/// of the level from [x] or [y].
base class TextureRegion {
  const TextureRegion(
    this.texture, {
    this.x = 0,
    this.y = 0,
    this.width = -1,
    this.height = -1,
    this.mipLevel = 0,
    this.slice = 0,
  });

  final Texture texture;
  final int x;
  final int y;
  final int width;
  final int height;
  final int mipLevel;
  final int slice;
}

// ---------------------------------------------------------------------------
// Render-target value types (mirroring flutter_gpu).
// ---------------------------------------------------------------------------

base class ColorAttachment {
  ColorAttachment({
    this.loadAction = LoadAction.clear,
    this.storeAction = StoreAction.store,
    vm.Vector4? clearValue,
    required this.texture,
    this.mipLevel = 0,
    this.slice = 0,
    this.resolveTexture,
  }) : clearValue = clearValue ?? vm.Vector4.zero();

  LoadAction loadAction;
  StoreAction storeAction;
  vm.Vector4 clearValue;
  Texture texture;

  /// The mip level of [texture] to render into.
  int mipLevel;

  /// The slice of [texture] to render into. Cubemap textures are not
  /// supported on the web backend, so this must be 0.
  // TODO(rendertarget): cubemap slices on the web backend.
  int slice;

  Texture? resolveTexture;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class DepthStencilAttachment {
  DepthStencilAttachment({
    this.depthLoadAction = LoadAction.clear,
    this.depthStoreAction = StoreAction.dontCare,
    this.depthClearValue = 0.0,
    this.stencilLoadAction = LoadAction.clear,
    this.stencilStoreAction = StoreAction.dontCare,
    this.stencilClearValue = 0,
    required this.texture,
    this.mipLevel = 0,
    this.slice = 0,
  });

  LoadAction depthLoadAction;
  StoreAction depthStoreAction;
  double depthClearValue;
  LoadAction stencilLoadAction;
  StoreAction stencilStoreAction;
  int stencilClearValue;
  Texture texture;

  /// The mip level of [texture] to render into.
  int mipLevel;

  /// The slice of [texture] to render into. Cubemap textures are not
  /// supported on the web backend, so this must be 0.
  int slice;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class StencilConfig {
  StencilConfig({
    this.compareFunction = CompareFunction.always,
    this.stencilFailureOperation = StencilOperation.keep,
    this.depthFailureOperation = StencilOperation.keep,
    this.depthStencilPassOperation = StencilOperation.keep,
    this.readMask = 0xFFFFFFFF,
    this.writeMask = 0xFFFFFFFF,
  });

  CompareFunction compareFunction;
  StencilOperation stencilFailureOperation;
  StencilOperation depthFailureOperation;
  StencilOperation depthStencilPassOperation;
  int readMask;
  int writeMask;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

enum StencilFace { both, front, back }

base class ColorBlendEquation {
  ColorBlendEquation({
    this.colorBlendOperation = BlendOperation.add,
    this.sourceColorBlendFactor = BlendFactor.one,
    this.destinationColorBlendFactor = BlendFactor.oneMinusSourceAlpha,
    this.alphaBlendOperation = BlendOperation.add,
    this.sourceAlphaBlendFactor = BlendFactor.one,
    this.destinationAlphaBlendFactor = BlendFactor.oneMinusSourceAlpha,
  });

  BlendOperation colorBlendOperation;
  BlendFactor sourceColorBlendFactor;
  BlendFactor destinationColorBlendFactor;
  BlendOperation alphaBlendOperation;
  BlendFactor sourceAlphaBlendFactor;
  BlendFactor destinationAlphaBlendFactor;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class SamplerOptions {
  SamplerOptions({
    this.minFilter = MinMagFilter.nearest,
    this.magFilter = MinMagFilter.nearest,
    this.mipFilter = MipFilter.nearest,
    this.widthAddressMode = SamplerAddressMode.clampToEdge,
    this.heightAddressMode = SamplerAddressMode.clampToEdge,
    this.maxAnisotropy = 1,
  });

  MinMagFilter minFilter;
  MinMagFilter magFilter;
  MipFilter mipFilter;
  SamplerAddressMode widthAddressMode;
  SamplerAddressMode heightAddressMode;

  /// The maximum anisotropy clamp used when sampling. The default value of 1
  /// disables anisotropic filtering. Mirrors `package:flutter_gpu`; applied via
  /// `EXT_texture_filter_anisotropic` and clamped to the device maximum.
  int maxAnisotropy;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class DepthRange {
  DepthRange({this.zNear = 0.0, this.zFar = 1.0});
  double zNear;
  double zFar;
}

base class Scissor {
  Scissor({this.x = 0, this.y = 0, this.width = 0, this.height = 0});
  int x, y, width, height;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class Viewport {
  Viewport({
    this.x = 0,
    this.y = 0,
    this.width = 0,
    this.height = 0,
    DepthRange? depthRange,
  }) : depthRange = depthRange ?? DepthRange();

  int x, y, width, height;
  DepthRange depthRange;

  /// The active backend's own form of this value, kept in step with it.
  @internal
  Object? backendData;
}

base class RenderTarget {
  const RenderTarget({
    this.colorAttachments = const <ColorAttachment>[],
    this.depthStencilAttachment,
  });

  RenderTarget.singleColor(
    ColorAttachment colorAttachment, {
    DepthStencilAttachment? depthStencilAttachment,
  }) : this(
         colorAttachments: [colorAttachment],
         depthStencilAttachment: depthStencilAttachment,
       );

  final List<ColorAttachment> colorAttachments;
  final DepthStencilAttachment? depthStencilAttachment;
}

enum CompletionStatus { successful, error }

typedef CompletionCallback = void Function(CompletionStatus status);
