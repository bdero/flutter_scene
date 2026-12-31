part of '_gpu.dart';

// Enum order and naming must match `package:flutter_gpu` exactly so
// consumer code typechecks the same way on both backends. Comments
// abbreviated; see flutter_gpu/src/formats.dart for authoritative docs.

enum StorageMode { hostVisible, devicePrivate, deviceTransient }

enum PixelFormat {
  unknown,
  a8UNormInt,
  r8UNormInt,
  r8g8UNormInt,
  r8g8b8a8UNormInt,
  r8g8b8a8UNormIntSRGB,
  b8g8r8a8UNormInt,
  b8g8r8a8UNormIntSRGB,
  r32g32b32a32Float,
  r16g16b16a16Float,
  r32Float,
  b10g10r10XR,
  b10g10r10XRSRGB,
  b10g10r10a10XR,
  s8UInt,
  d24UnormS8Uint,
  d32FloatS8UInt,
  // Block-compressed (sample-only) formats. Support varies by family; check
  // GpuContext.supportsTextureFormat before allocating.
  bc1RGBAUNormInt,
  bc1RGBAUNormIntSRGB,
  bc3RGBAUNormInt,
  bc3RGBAUNormIntSRGB,
  bc5RGUNormInt,
  bc7RGBAUNormInt,
  bc7RGBAUNormIntSRGB,
  etc2RGB8UNormInt,
  etc2RGB8UNormIntSRGB,
  etc2RGBA8UNormInt,
  etc2RGBA8UNormIntSRGB,
  astc4x4LDR,
  astc4x4LDRSRGB,
  astc8x8LDR,
  astc8x8LDRSRGB,
  astc4x4HDR,
  astc8x8HDR,

  // Sample-only data formats. Keep the existing enum indices stable.
  r16Float,
  r16g16Float,
  r16UNormInt,
  r16SNormInt,
  r16g16UNormInt,
  r16g16SNormInt,
  r16g16b16a16UNormInt;

  /// Whether this is an optional, sample-only normalized 16-bit format.
  @internal
  bool get isNormalized16Bit => switch (this) {
    r16UNormInt ||
    r16SNormInt ||
    r16g16UNormInt ||
    r16g16SNormInt ||
    r16g16b16a16UNormInt => true,
    _ => false,
  };

  /// Whether this is an optional, sample-only 16-bit format. Excludes
  /// `r16g16b16a16Float`, which every backend renders to.
  @internal
  bool get is16BitDataFormat =>
      this == r16Float || this == r16g16Float || isNormalized16Bit;

  /// Whether a texture of this format can only be sampled, never rendered to
  /// or written by a shader.
  @internal
  bool get isSampleOnly => isCompressed || is16BitDataFormat;

  /// Whether this is a block-compressed (sample-only) format.
  bool get isCompressed {
    switch (this) {
      case PixelFormat.bc1RGBAUNormInt:
      case PixelFormat.bc1RGBAUNormIntSRGB:
      case PixelFormat.bc3RGBAUNormInt:
      case PixelFormat.bc3RGBAUNormIntSRGB:
      case PixelFormat.bc5RGUNormInt:
      case PixelFormat.bc7RGBAUNormInt:
      case PixelFormat.bc7RGBAUNormIntSRGB:
      case PixelFormat.etc2RGB8UNormInt:
      case PixelFormat.etc2RGB8UNormIntSRGB:
      case PixelFormat.etc2RGBA8UNormInt:
      case PixelFormat.etc2RGBA8UNormIntSRGB:
      case PixelFormat.astc4x4LDR:
      case PixelFormat.astc4x4LDRSRGB:
      case PixelFormat.astc8x8LDR:
      case PixelFormat.astc8x8LDRSRGB:
      case PixelFormat.astc4x4HDR:
      case PixelFormat.astc8x8HDR:
        return true;
      default:
        return false;
    }
  }

  /// The block-compression family of this format, or null when it is
  /// uncompressed.
  @internal
  TextureCompressionFamily? get compressionFamily => switch (this) {
    PixelFormat.bc1RGBAUNormInt ||
    PixelFormat.bc1RGBAUNormIntSRGB ||
    PixelFormat.bc3RGBAUNormInt ||
    PixelFormat.bc3RGBAUNormIntSRGB ||
    PixelFormat.bc5RGUNormInt ||
    PixelFormat.bc7RGBAUNormInt ||
    PixelFormat.bc7RGBAUNormIntSRGB => TextureCompressionFamily.bc,
    PixelFormat.etc2RGB8UNormInt ||
    PixelFormat.etc2RGB8UNormIntSRGB ||
    PixelFormat.etc2RGBA8UNormInt ||
    PixelFormat.etc2RGBA8UNormIntSRGB => TextureCompressionFamily.etc2,
    PixelFormat.astc4x4LDR ||
    PixelFormat.astc4x4LDRSRGB ||
    PixelFormat.astc8x8LDR ||
    PixelFormat.astc8x8LDRSRGB => TextureCompressionFamily.astc,
    PixelFormat.astc4x4HDR ||
    PixelFormat.astc8x8HDR => TextureCompressionFamily.astcHdr,
    _ => null,
  };
}

/// Hardware families for block-compressed texture support.
enum TextureCompressionFamily {
  /// The BC formats (`bc1` through `bc7`), common on desktop GPUs.
  bc,

  /// The ETC2 formats, common on mobile GPUs.
  etc2,

  /// The low dynamic range ASTC formats, common on mobile and Apple GPUs.
  astc,

  /// The high dynamic range ASTC formats.
  astcHdr,
}

enum BlendFactor {
  zero,
  one,
  sourceColor,
  oneMinusSourceColor,
  sourceAlpha,
  oneMinusSourceAlpha,
  destinationColor,
  oneMinusDestinationColor,
  destinationAlpha,
  oneMinusDestinationAlpha,
  sourceAlphaSaturated,
  blendColor,
  oneMinusBlendColor,
  blendAlpha,
  oneMinusBlendAlpha,
}

enum BlendOperation { add, subtract, reverseSubtract }

enum LoadAction { dontCare, load, clear }

enum StoreAction {
  dontCare,
  store,
  multisampleResolve,
  storeAndMultisampleResolve,
}

enum ShaderStage { vertex, fragment }

enum MinMagFilter { nearest, linear }

enum MipFilter { nearest, linear }

enum SamplerAddressMode { clampToEdge, repeat, mirror }

enum IndexType { int16, int32 }

/// How a mesh's vertices assemble into what is drawn, a list or strip of
/// triangles or lines, or separate points.
/// {@category Geometry}
enum PrimitiveType { triangle, triangleStrip, line, lineStrip, point }

enum CullMode { none, frontFace, backFace }

enum WindingOrder { clockwise, counterClockwise }

enum PolygonMode { fill, line }

enum CompareFunction {
  never,
  always,
  less,
  equal,
  lessEqual,
  greater,
  notEqual,
  greaterEqual,
}

enum StencilOperation {
  keep,
  zero,
  setToReferenceValue,
  incrementClamp,
  decrementClamp,
  invert,
  incrementWrap,
  decrementWrap,
}

enum TextureType {
  texture2D,
  texture2DMultisample,
  textureCube,
  textureExternalOES,

  /// Layers of one size, sampled as `sampler2DArray`.
  texture2DArray,

  /// A 3D volumetric texture, sampled as `sampler3D`.
  texture3D,
}
