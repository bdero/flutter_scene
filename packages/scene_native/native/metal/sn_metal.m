// The Metal shim for scene_native. See ../sn_abi.h for the contract.
//
// Every entry point is called from the Dart isolate that owns the device,
// one call at a time. Completion and readback callbacks fire on Metal's own
// threads, so they are Dart listener callbacks, which post to the isolate.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>
#include <string.h>

#include "../sn_abi.h"

// Slots of retained objects addressed by handles that carry a generation, so
// a handle used after release resolves to nil.
@interface SNTable : NSObject
- (uint32_t)add:(id)object;
- (id)get:(uint32_t)handle;
- (void)remove:(uint32_t)handle;
@end

@implementation SNTable {
  NSMutableArray* _objects;
  NSMutableData* _generations;
  NSMutableArray<NSNumber*>* _free;
}

- (instancetype)init {
  if ((self = [super init])) {
    _objects = [NSMutableArray array];
    _generations = [NSMutableData data];
    _free = [NSMutableArray array];
  }
  return self;
}

- (uint32_t)add:(id)object {
  NSUInteger index;
  if (_free.count > 0) {
    index = _free.lastObject.unsignedIntegerValue;
    [_free removeLastObject];
    _objects[index] = object;
  } else {
    index = _objects.count;
    [_objects addObject:object];
    uint8_t zero = 0;
    [_generations appendBytes:&zero length:1];
  }
  uint8_t generation = ((uint8_t*)_generations.mutableBytes)[index];
  return ((uint32_t)generation << 24) | (uint32_t)(index + 1);
}

- (NSInteger)indexOf:(uint32_t)handle {
  uint32_t slot = handle & 0xFFFFFF;
  if (slot == 0 || slot > _objects.count) return -1;
  NSUInteger index = slot - 1;
  uint8_t generation = ((uint8_t*)_generations.mutableBytes)[index];
  if (generation != (uint8_t)(handle >> 24)) return -1;
  return (NSInteger)index;
}

- (id)get:(uint32_t)handle {
  NSInteger index = [self indexOf:handle];
  if (index < 0) return nil;
  id object = _objects[(NSUInteger)index];
  return object == [NSNull null] ? nil : object;
}

- (void)remove:(uint32_t)handle {
  NSInteger index = [self indexOf:handle];
  if (index < 0) return;
  _objects[(NSUInteger)index] = [NSNull null];
  ((uint8_t*)_generations.mutableBytes)[index]++;
  [_free addObject:@((NSUInteger)index)];
}
@end

@interface SNDevice : NSObject
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic, strong) id<MTLCommandQueue> queue;
@property(nonatomic, strong) SNTable* buffers;
@property(nonatomic, strong) SNTable* textures;
@property(nonatomic, strong) SNTable* shaders;
@property(nonatomic, strong) SNTable* pipelines;
@property(nonatomic, strong)
    NSMutableDictionary<NSNumber*, id<MTLSamplerState>>* samplers;
@property(nonatomic, strong)
    NSMutableDictionary<NSData*, id<MTLDepthStencilState>>* depthStates;
@end

@implementation SNDevice
@end

static SNDevice* Device(void* device) {
  return (__bridge SNDevice*)device;
}

static void SetError(char* out, uint32_t capacity, NSString* message) {
  if (out == NULL || capacity == 0) return;
  const char* utf8 = message.UTF8String ?: "unknown error";
  strlcpy(out, utf8, capacity);
}

// Indexed by scene_core's PixelFormat.
static MTLPixelFormat PixelFormatOf(uint32_t format) {
  static const MTLPixelFormat kFormats[] = {
      MTLPixelFormatInvalid,
      MTLPixelFormatA8Unorm,
      MTLPixelFormatR8Unorm,
      MTLPixelFormatRG8Unorm,
      MTLPixelFormatRGBA8Unorm,
      MTLPixelFormatRGBA8Unorm_sRGB,
      MTLPixelFormatBGRA8Unorm,
      MTLPixelFormatBGRA8Unorm_sRGB,
      MTLPixelFormatRGBA32Float,
      MTLPixelFormatRGBA16Float,
      MTLPixelFormatR32Float,
      MTLPixelFormatBGR10_XR,
      MTLPixelFormatBGR10_XR_sRGB,
      MTLPixelFormatBGRA10_XR,
      MTLPixelFormatStencil8,
      // Apple GPUs have no 24-bit depth, so it is widened.
      MTLPixelFormatDepth32Float_Stencil8,
      MTLPixelFormatDepth32Float_Stencil8,
      MTLPixelFormatBC1_RGBA,
      MTLPixelFormatBC1_RGBA_sRGB,
      MTLPixelFormatBC3_RGBA,
      MTLPixelFormatBC3_RGBA_sRGB,
      MTLPixelFormatBC5_RGUnorm,
      MTLPixelFormatBC7_RGBAUnorm,
      MTLPixelFormatBC7_RGBAUnorm_sRGB,
      MTLPixelFormatETC2_RGB8,
      MTLPixelFormatETC2_RGB8_sRGB,
      MTLPixelFormatEAC_RGBA8,
      MTLPixelFormatEAC_RGBA8_sRGB,
      MTLPixelFormatASTC_4x4_LDR,
      MTLPixelFormatASTC_4x4_sRGB,
      MTLPixelFormatASTC_8x8_LDR,
      MTLPixelFormatASTC_8x8_sRGB,
      MTLPixelFormatASTC_4x4_HDR,
      MTLPixelFormatASTC_8x8_HDR,
      MTLPixelFormatR16Float,
      MTLPixelFormatRG16Float,
      MTLPixelFormatR16Unorm,
      MTLPixelFormatR16Snorm,
      MTLPixelFormatRG16Unorm,
      MTLPixelFormatRG16Snorm,
      MTLPixelFormatRGBA16Unorm,
  };
  if (format >= sizeof(kFormats) / sizeof(kFormats[0])) {
    return MTLPixelFormatInvalid;
  }
  return kFormats[format];
}

// Bytes per texel of an uncompressed color format, or 0.
static NSUInteger BytesPerTexel(MTLPixelFormat format) {
  switch (format) {
    case MTLPixelFormatA8Unorm:
    case MTLPixelFormatR8Unorm:
      return 1;
    case MTLPixelFormatRG8Unorm:
    case MTLPixelFormatR16Float:
    case MTLPixelFormatR16Unorm:
    case MTLPixelFormatR16Snorm:
      return 2;
    case MTLPixelFormatRGBA8Unorm:
    case MTLPixelFormatRGBA8Unorm_sRGB:
    case MTLPixelFormatBGRA8Unorm:
    case MTLPixelFormatBGRA8Unorm_sRGB:
    case MTLPixelFormatR32Float:
    case MTLPixelFormatBGR10_XR:
    case MTLPixelFormatBGR10_XR_sRGB:
    case MTLPixelFormatRG16Float:
    case MTLPixelFormatRG16Unorm:
    case MTLPixelFormatRG16Snorm:
      return 4;
    case MTLPixelFormatBGRA10_XR:
    case MTLPixelFormatRGBA16Float:
    case MTLPixelFormatRGBA16Unorm:
      return 8;
    case MTLPixelFormatRGBA32Float:
      return 16;
    default:
      return 0;
  }
}

static BOOL IsDepthOrStencil(MTLPixelFormat format) {
  return format == MTLPixelFormatStencil8 ||
         format == MTLPixelFormatDepth32Float_Stencil8 ||
         format == MTLPixelFormatDepth32Float;
}

static MTLCompareFunction CompareOf(uint32_t value) {
  static const MTLCompareFunction kCompare[] = {
      MTLCompareFunctionNever,        MTLCompareFunctionAlways,
      MTLCompareFunctionLess,         MTLCompareFunctionEqual,
      MTLCompareFunctionLessEqual,    MTLCompareFunctionGreater,
      MTLCompareFunctionNotEqual,     MTLCompareFunctionGreaterEqual,
  };
  return value < 8 ? kCompare[value] : MTLCompareFunctionAlways;
}

static MTLPrimitiveType PrimitiveOf(uint32_t value) {
  static const MTLPrimitiveType kPrimitives[] = {
      MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip,
      MTLPrimitiveTypeLine,     MTLPrimitiveTypeLineStrip,
      MTLPrimitiveTypePoint,
  };
  return value < 5 ? kPrimitives[value] : MTLPrimitiveTypeTriangle;
}

static MTLSamplerAddressMode AddressModeOf(uint32_t value) {
  switch (value) {
    case 1:
      return MTLSamplerAddressModeRepeat;
    case 2:
      return MTLSamplerAddressModeMirrorRepeat;
    default:
      return MTLSamplerAddressModeClampToEdge;
  }
}

static MTLVertexFormat VertexFormatOf(uint32_t value) {
  static const MTLVertexFormat kFormats[] = {
      MTLVertexFormatFloat, MTLVertexFormatFloat2, MTLVertexFormatFloat3,
      MTLVertexFormatFloat4, MTLVertexFormatUInt,  MTLVertexFormatUInt2,
      MTLVertexFormatUInt3, MTLVertexFormatUInt4,  MTLVertexFormatInt,
      MTLVertexFormatInt2,  MTLVertexFormatInt3,   MTLVertexFormatInt4,
  };
  return value < 12 ? kFormats[value] : MTLVertexFormatInvalid;
}

uint32_t sn_abi_version(void) {
  return SN_ABI_VERSION;
}

uint32_t sn_api(void) {
  return SN_API_METAL;
}

void sn_free(void* memory) {
  free(memory);
}

void* sn_device_create(void) {
  @autoreleasepool {
    id<MTLDevice> metal = MTLCreateSystemDefaultDevice();
    if (metal == nil) return NULL;
    SNDevice* device = [[SNDevice alloc] init];
    device.device = metal;
    device.queue = [metal newCommandQueue];
    device.buffers = [[SNTable alloc] init];
    device.textures = [[SNTable alloc] init];
    device.shaders = [[SNTable alloc] init];
    device.pipelines = [[SNTable alloc] init];
    device.samplers = [NSMutableDictionary dictionary];
    device.depthStates = [NSMutableDictionary dictionary];
    return (__bridge_retained void*)device;
  }
}

void sn_device_destroy(void* device) {
  @autoreleasepool {
    CFRelease(device);
  }
}

void sn_device_name(void* device, char* out, uint32_t capacity) {
  @autoreleasepool {
    SetError(out, capacity, Device(device).device.name);
  }
}

uint32_t sn_buffer_create(void* device, uint64_t size, void** contents) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    id<MTLBuffer> buffer =
        [d.device newBufferWithLength:(NSUInteger)(size < 4 ? 4 : size)
                              options:MTLResourceStorageModeShared];
    if (buffer == nil) return 0;
    if (contents != NULL) *contents = buffer.contents;
    return [d.buffers add:buffer];
  }
}

void sn_buffer_release(void* device, uint32_t buffer) {
  @autoreleasepool {
    [Device(device).buffers remove:buffer];
  }
}

// Buffers are shared memory, so there is nothing to upload.
void sn_buffer_sync(void* device, const uint32_t* words, uint64_t count) {
  (void)device;
  (void)words;
  (void)count;
}

uint32_t sn_texture_create(void* device, const uint32_t* words) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    uint32_t type = words[0];
    MTLPixelFormat format = PixelFormatOf(words[1]);
    uint32_t depthOrLayers = words[4];
    uint32_t sampleCount = words[6];
    uint32_t usage = words[7];
    uint32_t storage = words[8];
    if (format == MTLPixelFormatInvalid) return 0;

    MTLTextureDescriptor* descriptor = [[MTLTextureDescriptor alloc] init];
    descriptor.pixelFormat = format;
    descriptor.width = words[2];
    descriptor.height = words[3];
    descriptor.mipmapLevelCount = words[5] < 1 ? 1 : words[5];
    switch (type) {
      case 1:
        descriptor.textureType = MTLTextureType2DMultisample;
        descriptor.sampleCount = sampleCount;
        break;
      case 2:
        descriptor.textureType = MTLTextureTypeCube;
        break;
      case 4:
        descriptor.textureType = MTLTextureType2DArray;
        descriptor.arrayLength = depthOrLayers < 1 ? 1 : depthOrLayers;
        break;
      case 5:
        descriptor.textureType = MTLTextureType3D;
        descriptor.depth = depthOrLayers < 1 ? 1 : depthOrLayers;
        break;
      case 0:
        descriptor.textureType = sampleCount > 1 ? MTLTextureType2DMultisample
                                                 : MTLTextureType2D;
        if (sampleCount > 1) descriptor.sampleCount = sampleCount;
        break;
      default:
        return 0;
    }
    MTLTextureUsage metalUsage = MTLTextureUsageUnknown;
    if (usage & SN_USAGE_RENDER_TARGET) metalUsage |= MTLTextureUsageRenderTarget;
    if (usage & SN_USAGE_SHADER_READ) metalUsage |= MTLTextureUsageShaderRead;
    if (usage & SN_USAGE_SHADER_WRITE) metalUsage |= MTLTextureUsageShaderWrite;
    descriptor.usage = metalUsage;
    // TODO(native-private-textures): keep single-sample color textures the
    // CPU never touches in private storage, and transient attachments
    // memoryless. Shared storage is what lets sn_texture_write replace texels
    // without a staging blit.
    BOOL cpuVisible = descriptor.textureType != MTLTextureType2DMultisample &&
                      !IsDepthOrStencil(format) && storage != 2;
    descriptor.storageMode =
        cpuVisible ? MTLStorageModeShared : MTLStorageModePrivate;
    id<MTLTexture> texture = [d.device newTextureWithDescriptor:descriptor];
    if (texture == nil) return 0;
    return [d.textures add:texture];
  }
}

void sn_texture_release(void* device, uint32_t texture) {
  @autoreleasepool {
    [Device(device).textures remove:texture];
  }
}

static NSUInteger MipSize(NSUInteger base, uint32_t mip) {
  NSUInteger size = base >> mip;
  return size < 1 ? 1 : size;
}

int32_t sn_texture_write(void* device, uint32_t texture, uint32_t mip,
                         uint32_t slice, const uint8_t* bytes,
                         uint64_t length) {
  @autoreleasepool {
    id<MTLTexture> target = [Device(device).textures get:texture];
    if (target == nil) return 1;
    if (target.storageMode != MTLStorageModeShared) return 2;
    NSUInteger texel = BytesPerTexel(target.pixelFormat);
    if (texel == 0) return 3;
    NSUInteger width = MipSize(target.width, mip);
    NSUInteger height = MipSize(target.height, mip);
    if (length < (uint64_t)(width * height * texel)) return 4;
    BOOL volume = target.textureType == MTLTextureType3D;
    MTLRegion region = MTLRegionMake3D(0, 0, volume ? slice : 0, width, height, 1);
    [target replaceRegion:region
              mipmapLevel:mip
                    slice:volume ? 0 : slice
                withBytes:bytes
              bytesPerRow:width * texel
            bytesPerImage:width * height * texel];
    return 0;
  }
}

int32_t sn_texture_read(void* device, uint32_t texture, uint32_t mip,
                        uint32_t slice, sn_readback_fn callback,
                        uint64_t token) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    id<MTLTexture> source = [d.textures get:texture];
    if (source == nil) return 1;
    NSUInteger texel = BytesPerTexel(source.pixelFormat);
    if (texel == 0 || source.textureType == MTLTextureType2DMultisample) {
      return 3;
    }
    NSUInteger width = MipSize(source.width, mip);
    NSUInteger height = MipSize(source.height, mip);
    NSUInteger rowBytes = width * texel;
    NSUInteger length = rowBytes * height;
    id<MTLBuffer> staging =
        [d.device newBufferWithLength:length
                              options:MTLResourceStorageModeShared];
    if (staging == nil) return 5;
    BOOL volume = source.textureType == MTLTextureType3D;
    id<MTLCommandBuffer> commands = [d.queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:source
                 sourceSlice:volume ? 0 : slice
                 sourceLevel:mip
                sourceOrigin:MTLOriginMake(0, 0, volume ? slice : 0)
                  sourceSize:MTLSizeMake(width, height, 1)
                    toBuffer:staging
           destinationOffset:0
      destinationBytesPerRow:rowBytes
    destinationBytesPerImage:length];
    [blit endEncoding];
    [commands addCompletedHandler:^(id<MTLCommandBuffer> done) {
      if (done.status != MTLCommandBufferStatusCompleted) {
        callback(token, NULL, 0, 1);
        return;
      }
      uint8_t* copy = malloc(length);
      memcpy(copy, staging.contents, length);
      callback(token, copy, length, 0);
    }];
    [commands commit];
    return 0;
  }
}

uint32_t sn_shader_create(void* device, const uint8_t* source, uint64_t length,
                          uint32_t stage, const char* entrypoint, char* error,
                          uint32_t error_capacity) {
  // The source names its own stage.
  (void)stage;
  @autoreleasepool {
    SNDevice* d = Device(device);
    // The bundle pads its source with a trailing NUL.
    while (length > 0 && source[length - 1] == 0) length--;
    NSString* text = [[NSString alloc] initWithBytes:source
                                              length:(NSUInteger)length
                                            encoding:NSUTF8StringEncoding];
    if (text == nil) {
      SetError(error, error_capacity, @"The shader source is not UTF-8.");
      return 0;
    }
    // TODO(native-async-shaders): compile off the calling thread and cache
    // the result, so a first draw does not wait on the compiler.
    NSError* failure = nil;
    id<MTLLibrary> library = [d.device newLibraryWithSource:text
                                                    options:nil
                                                      error:&failure];
    if (library == nil) {
      SetError(error, error_capacity, failure.localizedDescription);
      return 0;
    }
    id<MTLFunction> function =
        [library newFunctionWithName:@(entrypoint)];
    if (function == nil) {
      SetError(error, error_capacity,
               [NSString stringWithFormat:@"No function named %s.", entrypoint]);
      return 0;
    }
    return [d.shaders add:function];
  }
}

void sn_shader_release(void* device, uint32_t shader) {
  @autoreleasepool {
    [Device(device).shaders remove:shader];
  }
}

uint32_t sn_render_pipeline_create(void* device, const uint32_t* words,
                                   char* error, uint32_t error_capacity) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    const uint32_t* w = words;
    id<MTLFunction> vertex = [d.shaders get:*w++];
    id<MTLFunction> fragment = [d.shaders get:*w++];
    if (vertex == nil || fragment == nil) {
      SetError(error, error_capacity, @"A pipeline shader was released.");
      return 0;
    }
    MTLRenderPipelineDescriptor* descriptor =
        [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.vertexFunction = vertex;
    descriptor.fragmentFunction = fragment;
    uint32_t sampleCount = *w++;
    descriptor.rasterSampleCount = sampleCount < 1 ? 1 : sampleCount;
    descriptor.depthAttachmentPixelFormat = PixelFormatOf(*w++);
    descriptor.stencilAttachmentPixelFormat = PixelFormatOf(*w++);
    // A stencil-only target has no depth plane.
    if (descriptor.depthAttachmentPixelFormat == MTLPixelFormatStencil8) {
      descriptor.depthAttachmentPixelFormat = MTLPixelFormatInvalid;
    }
    // Metal sets the fill mode on the encoder, and needs the topology class
    // only for layered targets, so both words are skipped. The resource
    // layout at the end of the descriptor is for APIs with layouts.
    w += 2;
    uint32_t colorCount = *w++;
    for (uint32_t i = 0; i < colorCount; i++) {
      MTLRenderPipelineColorAttachmentDescriptor* color =
          descriptor.colorAttachments[i];
      color.pixelFormat = PixelFormatOf(*w++);
      color.blendingEnabled = *w++ != 0;
      color.sourceRGBBlendFactor = (MTLBlendFactor)*w++;
      color.destinationRGBBlendFactor = (MTLBlendFactor)*w++;
      color.rgbBlendOperation = (MTLBlendOperation)*w++;
      color.sourceAlphaBlendFactor = (MTLBlendFactor)*w++;
      color.destinationAlphaBlendFactor = (MTLBlendFactor)*w++;
      color.alphaBlendOperation = (MTLBlendOperation)*w++;
    }
    MTLVertexDescriptor* layout = [[MTLVertexDescriptor alloc] init];
    uint32_t bufferCount = *w++;
    for (uint32_t i = 0; i < bufferCount; i++) {
      uint32_t index = *w++;
      layout.layouts[index].stride = *w++;
      layout.layouts[index].stepFunction = *w++ == 1
                                               ? MTLVertexStepFunctionPerInstance
                                               : MTLVertexStepFunctionPerVertex;
      layout.layouts[index].stepRate = 1;
    }
    uint32_t attributeCount = *w++;
    for (uint32_t i = 0; i < attributeCount; i++) {
      uint32_t location = *w++;
      layout.attributes[location].format = VertexFormatOf(*w++);
      layout.attributes[location].offset = *w++;
      layout.attributes[location].bufferIndex = *w++;
    }
    if (attributeCount > 0) descriptor.vertexDescriptor = layout;

    NSError* failure = nil;
    id<MTLRenderPipelineState> state =
        [d.device newRenderPipelineStateWithDescriptor:descriptor
                                                 error:&failure];
    if (state == nil) {
      SetError(error, error_capacity, failure.localizedDescription);
      return 0;
    }
    return [d.pipelines add:state];
  }
}

void sn_render_pipeline_release(void* device, uint32_t pipeline) {
  @autoreleasepool {
    [Device(device).pipelines remove:pipeline];
  }
}

static id<MTLSamplerState> SamplerFor(SNDevice* d, uint32_t key) {
  id<MTLSamplerState> cached = d.samplers[@(key)];
  if (cached != nil) return cached;
  MTLSamplerDescriptor* descriptor = [[MTLSamplerDescriptor alloc] init];
  descriptor.minFilter = (key & 1) ? MTLSamplerMinMagFilterLinear
                                   : MTLSamplerMinMagFilterNearest;
  descriptor.magFilter = (key & 2) ? MTLSamplerMinMagFilterLinear
                                   : MTLSamplerMinMagFilterNearest;
  if (key & 8) {
    descriptor.mipFilter =
        (key & 4) ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
  } else {
    descriptor.mipFilter = MTLSamplerMipFilterNotMipmapped;
  }
  descriptor.sAddressMode = AddressModeOf((key >> 4) & 3);
  descriptor.tAddressMode = AddressModeOf((key >> 6) & 3);
  // The interface has no depth address mode, so volumes follow the height.
  descriptor.rAddressMode = descriptor.tAddressMode;
  uint32_t anisotropy = (key >> 8) & 0xFF;
  descriptor.maxAnisotropy = anisotropy < 1 ? 1 : anisotropy;
  id<MTLSamplerState> state =
      [d.device newSamplerStateWithDescriptor:descriptor];
  d.samplers[@(key)] = state;
  return state;
}

static MTLStencilDescriptor* StencilFace(const uint32_t* w) {
  MTLStencilDescriptor* face = [[MTLStencilDescriptor alloc] init];
  face.stencilCompareFunction = CompareOf(w[0]);
  face.stencilFailureOperation = (MTLStencilOperation)w[1];
  face.depthFailureOperation = (MTLStencilOperation)w[2];
  face.depthStencilPassOperation = (MTLStencilOperation)w[3];
  face.readMask = w[4];
  face.writeMask = w[5];
  return face;
}

// words: depth compare, depth write, stencil enabled, then six words for
// the front face and six for the back.
static id<MTLDepthStencilState> DepthStateFor(SNDevice* d,
                                              const uint32_t* words) {
  NSData* key = [NSData dataWithBytes:words length:15 * sizeof(uint32_t)];
  id<MTLDepthStencilState> cached = d.depthStates[key];
  if (cached != nil) return cached;
  MTLDepthStencilDescriptor* descriptor =
      [[MTLDepthStencilDescriptor alloc] init];
  descriptor.depthCompareFunction = CompareOf(words[0]);
  descriptor.depthWriteEnabled = words[1] != 0;
  if (words[2] != 0) {
    descriptor.frontFaceStencil = StencilFace(words + 3);
    descriptor.backFaceStencil = StencilFace(words + 9);
  }
  id<MTLDepthStencilState> state =
      [d.device newDepthStencilStateWithDescriptor:descriptor];
  d.depthStates[key] = state;
  return state;
}

static uint64_t Wide(const uint32_t* w) {
  return (uint64_t)w[0] | ((uint64_t)w[1] << 32);
}

static float Float(uint32_t word) {
  float value;
  memcpy(&value, &word, sizeof(value));
  return value;
}

static NSString* BeginRenderPass(SNDevice* d,
                                 id<MTLCommandBuffer> commands,
                                 const uint32_t* w,
                                 id<MTLRenderCommandEncoder>* encoder) {
  MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
  uint32_t colorCount = *w++;
  for (uint32_t i = 0; i < colorCount; i++) {
    id<MTLTexture> texture = [d.textures get:w[0]];
    if (texture == nil) return @"A color attachment was released.";
    MTLRenderPassColorAttachmentDescriptor* color = pass.colorAttachments[i];
    color.texture = texture;
    color.level = w[1];
    if (texture.textureType == MTLTextureType3D) {
      color.depthPlane = w[2];
    } else {
      color.slice = w[2];
    }
    color.loadAction = (MTLLoadAction)w[3];
    color.storeAction = (MTLStoreAction)w[4];
    color.clearColor =
        MTLClearColorMake(Float(w[5]), Float(w[6]), Float(w[7]), Float(w[8]));
    if (w[9] != 0) {
      id<MTLTexture> resolve = [d.textures get:w[9]];
      if (resolve == nil) return @"A resolve attachment was released.";
      color.resolveTexture = resolve;
    }
    w += 10;
  }
  if (w[0] != 0) {
    id<MTLTexture> texture = [d.textures get:w[0]];
    if (texture == nil) return @"The depth attachment was released.";
    if (texture.pixelFormat != MTLPixelFormatStencil8) {
      pass.depthAttachment.texture = texture;
      pass.depthAttachment.level = w[1];
      pass.depthAttachment.slice = w[2];
      pass.depthAttachment.loadAction = (MTLLoadAction)w[3];
      pass.depthAttachment.storeAction = (MTLStoreAction)w[4];
      pass.depthAttachment.clearDepth = Float(w[5]);
    }
    if (texture.pixelFormat != MTLPixelFormatDepth32Float) {
      pass.stencilAttachment.texture = texture;
      pass.stencilAttachment.level = w[1];
      pass.stencilAttachment.slice = w[2];
      pass.stencilAttachment.loadAction = (MTLLoadAction)w[6];
      pass.stencilAttachment.storeAction = (MTLStoreAction)w[7];
      pass.stencilAttachment.clearStencil = w[8];
    }
  }
  *encoder = [commands renderCommandEncoderWithDescriptor:pass];
  return *encoder == nil ? @"Metal refused the render pass." : nil;
}

// TODO(native-window-metal): open a window and present to it.
uint32_t sn_window_create(void* device, const char* title, uint32_t width,
                          uint32_t height, char* error,
                          uint32_t error_capacity) {
  (void)device;
  (void)title;
  (void)width;
  (void)height;
  SetError(error, error_capacity, @"The Metal shim has no window yet.");
  return 0;
}

void sn_window_destroy(void* device, uint32_t window) {
  (void)device;
  (void)window;
}

void sn_window_metrics(void* device, uint32_t window, uint32_t* out) {
  (void)device;
  (void)window;
  (void)out;
}

uint32_t sn_window_poll(void* device, uint32_t window, uint32_t* out,
                        uint32_t capacity) {
  (void)device;
  (void)window;
  (void)out;
  (void)capacity;
  return 0;
}

void sn_window_wait(void* device, uint32_t window, sn_completion_fn callback,
                    uint64_t token) {
  (void)device;
  (void)window;
  (void)callback;
  (void)token;
}

int32_t sn_submit(void* device, const uint32_t* words, uint64_t count,
                  sn_completion_fn callback, uint64_t token, char* error,
                  uint32_t error_capacity) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    id<MTLCommandBuffer> commands = [d.queue commandBuffer];
    id<MTLRenderCommandEncoder> render = nil;
    id<MTLBuffer> indexBuffer = nil;
    uint64_t indexOffset = 0;
    MTLIndexType indexType = MTLIndexTypeUInt16;
    NSString* failure = nil;

    const uint32_t* w = words;
    const uint32_t* end = words + count;
    while (w < end && failure == nil) {
      uint32_t opcode = w[0] & 0xFFFF;
      uint32_t length = w[0] >> 16;
      if (length == 0 || w + length > end) {
        failure = @"The command stream is malformed.";
        break;
      }
      const uint32_t* a = w + 1;
      if (opcode != SN_OP_BEGIN_RENDER_PASS &&
          opcode != SN_OP_COPY_BUFFER_TO_TEXTURE && opcode != SN_OP_END_PASS &&
          render == nil) {
        failure = @"A pass command was recorded outside a render pass.";
        break;
      }
      switch (opcode) {
        case SN_OP_BEGIN_RENDER_PASS:
          [render endEncoding];
          render = nil;
          indexBuffer = nil;
          failure = BeginRenderPass(d, commands, a, &render);
          break;
        case SN_OP_END_PASS:
          [render endEncoding];
          render = nil;
          break;
        case SN_OP_SET_PIPELINE: {
          id<MTLRenderPipelineState> state = [d.pipelines get:a[0]];
          if (state == nil) {
            failure = @"A pipeline was released.";
          } else {
            [render setRenderPipelineState:state];
          }
          break;
        }
        case SN_OP_SET_DEPTH_STENCIL:
          [render setDepthStencilState:DepthStateFor(d, a)];
          break;
        case SN_OP_SET_VERTEX_BUFFER: {
          id<MTLBuffer> buffer = [d.buffers get:a[1]];
          if (buffer == nil) {
            failure = @"A vertex buffer was released.";
          } else {
            [render setVertexBuffer:buffer
                             offset:(NSUInteger)Wide(a + 2)
                            atIndex:a[0]];
          }
          break;
        }
        case SN_OP_SET_INDEX_BUFFER:
          indexBuffer = [d.buffers get:a[0]];
          indexOffset = Wide(a + 1);
          indexType = a[3] == 1 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
          if (indexBuffer == nil) failure = @"An index buffer was released.";
          break;
        case SN_OP_SET_UNIFORM: {
          id<MTLBuffer> buffer = [d.buffers get:a[2]];
          if (buffer == nil) {
            failure = @"A uniform buffer was released.";
          } else if (a[0] == SN_STAGE_VERTEX) {
            [render setVertexBuffer:buffer
                             offset:(NSUInteger)Wide(a + 3)
                            atIndex:a[1]];
          } else {
            [render setFragmentBuffer:buffer
                               offset:(NSUInteger)Wide(a + 3)
                              atIndex:a[1]];
          }
          break;
        }
        case SN_OP_SET_TEXTURE: {
          id<MTLTexture> texture = [d.textures get:a[2]];
          if (texture == nil) {
            failure = @"A bound texture was released.";
          } else if (a[0] == SN_STAGE_VERTEX) {
            [render setVertexTexture:texture atIndex:a[1]];
            [render setVertexSamplerState:SamplerFor(d, a[3]) atIndex:a[1]];
          } else {
            [render setFragmentTexture:texture atIndex:a[1]];
            [render setFragmentSamplerState:SamplerFor(d, a[3]) atIndex:a[1]];
          }
          break;
        }
        case SN_OP_SET_VIEWPORT: {
          MTLViewport viewport = {Float(a[0]), Float(a[1]), Float(a[2]),
                                  Float(a[3]), Float(a[4]), Float(a[5])};
          [render setViewport:viewport];
          break;
        }
        case SN_OP_SET_SCISSOR: {
          MTLScissorRect rect = {a[0], a[1], a[2], a[3]};
          [render setScissorRect:rect];
          break;
        }
        case SN_OP_SET_CULL_MODE:
          [render setCullMode:(MTLCullMode)a[0]];
          break;
        case SN_OP_SET_WINDING:
          [render setFrontFacingWinding:(MTLWinding)a[0]];
          break;
        case SN_OP_SET_POLYGON_MODE:
          [render setTriangleFillMode:(MTLTriangleFillMode)a[0]];
          break;
        case SN_OP_SET_STENCIL_REFERENCE:
          [render setStencilReferenceValue:a[0]];
          break;
        case SN_OP_DRAW:
          [render drawPrimitives:PrimitiveOf(a[0])
                     vertexStart:0
                     vertexCount:a[1]
                   instanceCount:a[2]];
          break;
        case SN_OP_DRAW_INDEXED:
          if (indexBuffer == nil) {
            failure = @"An indexed draw has no index buffer.";
            break;
          }
          [render drawIndexedPrimitives:PrimitiveOf(a[0])
                             indexCount:a[1]
                              indexType:indexType
                            indexBuffer:indexBuffer
                      indexBufferOffset:(NSUInteger)indexOffset
                          instanceCount:a[2]];
          break;
        case SN_OP_COPY_BUFFER_TO_TEXTURE: {
          [render endEncoding];
          render = nil;
          id<MTLBuffer> buffer = [d.buffers get:a[0]];
          id<MTLTexture> texture = [d.textures get:a[3]];
          NSUInteger texel =
              texture == nil ? 0 : BytesPerTexel(texture.pixelFormat);
          if (buffer == nil || texture == nil || texel == 0) {
            failure = @"A buffer to texture copy names a missing resource.";
            break;
          }
          BOOL volume = texture.textureType == MTLTextureType3D;
          id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
          [blit copyFromBuffer:buffer
                   sourceOffset:(NSUInteger)Wide(a + 1)
              sourceBytesPerRow:a[6] * texel
            sourceBytesPerImage:a[6] * a[7] * texel
                     sourceSize:MTLSizeMake(a[6], a[7], 1)
                      toTexture:texture
               destinationSlice:volume ? 0 : a[9]
               destinationLevel:a[8]
              destinationOrigin:MTLOriginMake(a[4], a[5], volume ? a[9] : 0)];
          [blit endEncoding];
          break;
        }
        default:
          failure = [NSString stringWithFormat:@"Unknown opcode %u.", opcode];
          break;
      }
      w += length;
    }
    [render endEncoding];
    if (failure != nil) {
      SetError(error, error_capacity, failure);
      return 1;
    }
    [commands addCompletedHandler:^(id<MTLCommandBuffer> done) {
      if (callback != NULL) {
        callback(token, done.status == MTLCommandBufferStatusCompleted ? 0 : 1);
      }
    }];
    [commands commit];
    return 0;
  }
}
