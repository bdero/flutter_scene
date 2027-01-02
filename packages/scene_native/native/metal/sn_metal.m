// The Metal shim for scene_native. See ../sn_abi.h for the contract.
//
// Every entry point is called from the Dart isolate that owns the device,
// one call at a time. Completion and readback callbacks fire on Metal's own
// threads, so they are Dart listener callbacks, which post to the isolate.
//
// A window lives on the process's main thread, as AppKit requires. Where
// Dart runs on another thread and leaves the main one idle, which is what
// the Dart SDK's own runtime does, the shim runs the application's event
// loop there for as long as a window is open. See TakeMainThread.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <TargetConditionals.h>

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include <mach/mach.h>
#include <os/lock.h>
#include <pthread.h>
#include <signal.h>
#endif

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
@property(nonatomic, strong) SNTable* windows;
@property(nonatomic, strong) id<MTLRenderPipelineState> presentPipeline;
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

static void CloseWindowsOf(void* device);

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
    device.windows = [[SNTable alloc] init];
    device.samplers = [NSMutableDictionary dictionary];
    device.depthStates = [NSMutableDictionary dictionary];
    return (__bridge_retained void*)device;
  }
}

void sn_device_destroy(void* device) {
  @autoreleasepool {
    CloseWindowsOf(device);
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

#if TARGET_OS_OSX

@class SNWindow;

// The view a window draws in, which hands what the user does to its window.
@interface SNView : NSView
@property(nonatomic, weak) SNWindow* owner;
@end

// A window and what Dart reads of it. The window, its view and its display
// link belong to the main thread. Everything under the lock is read and
// written from both threads.
@interface SNWindow : NSObject <NSWindowDelegate>
@property(nonatomic, strong) NSWindow* window;
@property(nonatomic, strong) SNView* view;
@property(nonatomic, strong) CAMetalLayer* layer;
@property(nonatomic, strong) id link;
@property(nonatomic, assign) void* owner;
- (void)push:(uint32_t)kind
           a:(uint32_t)a
           b:(uint32_t)b
           c:(uint32_t)c
           d:(uint32_t)d;
- (void)measure;
- (void)readMetrics:(uint32_t*)out;
- (uint32_t)poll:(uint32_t*)out capacity:(uint32_t)capacity;
- (void)wait:(sn_completion_fn)callback token:(uint64_t)token;
- (void)presented;
- (void)close;
@end

@implementation SNWindow {
  os_unfair_lock _lock;
  NSMutableData* _events;
  sn_completion_fn _callback;
  uint64_t _token;
  uint32_t _width;
  uint32_t _height;
  uint32_t _dotsPerInch;
  BOOL _focused;
  BOOL _minimized;
  BOOL _frameReady;
  BOOL _closed;
}

- (instancetype)init {
  if ((self = [super init])) {
    _lock = OS_UNFAIR_LOCK_INIT;
    _events = [NSMutableData data];
    _dotsPerInch = 96;
  }
  return self;
}

// Calls back when a frame can be taken or an event is waiting, if Dart has
// asked. Takes the lock held and returns it released. Dart cannot be called
// back from inside its own call, so inDartCall sends it from another thread.
- (void)wakeLocked:(BOOL)inDartCall {
  sn_completion_fn callback = NULL;
  uint64_t token = 0;
  if (_callback != NULL && !_closed && (_frameReady || _events.length > 0)) {
    callback = _callback;
    token = _token;
    _callback = NULL;
  }
  os_unfair_lock_unlock(&_lock);
  if (callback == NULL) return;
  if (!inDartCall) {
    callback(token, 0);
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    callback(token, 0);
  });
}

- (void)push:(uint32_t)kind
           a:(uint32_t)a
           b:(uint32_t)b
           c:(uint32_t)c
           d:(uint32_t)d {
  uint32_t event[SN_EVENT_WORDS] = {kind, a, b, c, d};
  os_unfair_lock_lock(&_lock);
  NSUInteger size = sizeof(event);
  uint32_t* last =
      _events.length < size
          ? NULL
          : (uint32_t*)((uint8_t*)_events.mutableBytes + _events.length - size);
  if (kind == SN_EVENT_POINTER_MOVE && last != NULL &&
      last[0] == SN_EVENT_POINTER_MOVE) {
    // Only where the pointer is now matters, so a queue nobody is reading
    // does not grow with every move.
    memcpy(last, event, size);
  } else {
    [_events appendBytes:event length:size];
  }
  [self wakeLocked:NO];
}

// Sizes the drawable to the view, in the pixels of the display it is on.
- (void)measure {
  CGFloat scale = self.window.backingScaleFactor;
  NSSize size = self.view.bounds.size;
  uint32_t width = (uint32_t)lround(size.width * scale);
  uint32_t height = (uint32_t)lround(size.height * scale);
  self.layer.contentsScale = scale;
  self.layer.drawableSize = CGSizeMake(width, height);
  os_unfair_lock_lock(&_lock);
  BOOL changed = width != _width || height != _height ||
                 _dotsPerInch != (uint32_t)lround(96 * scale);
  _width = width;
  _height = height;
  _dotsPerInch = (uint32_t)lround(96 * scale);
  uint32_t minimized = _minimized;
  os_unfair_lock_unlock(&_lock);
  if (changed) {
    [self push:SN_EVENT_RESIZE
             a:width
             b:height
             c:(uint32_t)lround(96 * scale)
             d:minimized];
  }
}

- (void)readMetrics:(uint32_t*)out {
  os_unfair_lock_lock(&_lock);
  out[0] = _width;
  out[1] = _height;
  out[2] = _dotsPerInch;
  out[3] = _focused;
  out[4] = _frameReady;
  out[5] = _minimized;
  os_unfair_lock_unlock(&_lock);
}

- (uint32_t)poll:(uint32_t*)out capacity:(uint32_t)capacity {
  os_unfair_lock_lock(&_lock);
  NSUInteger size = sizeof(uint32_t) * SN_EVENT_WORDS;
  NSUInteger events = MIN(_events.length / size, capacity / SN_EVENT_WORDS);
  memcpy(out, _events.bytes, events * size);
  [_events replaceBytesInRange:NSMakeRange(0, events * size)
                     withBytes:NULL
                        length:0];
  os_unfair_lock_unlock(&_lock);
  return (uint32_t)(events * SN_EVENT_WORDS);
}

- (void)wait:(sn_completion_fn)callback token:(uint64_t)token {
  os_unfair_lock_lock(&_lock);
  _callback = callback;
  _token = token;
  [self wakeLocked:YES];
}

// A frame was handed to the display, which takes the next at its refresh.
- (void)presented {
  os_unfair_lock_lock(&_lock);
  _frameReady = NO;
  os_unfair_lock_unlock(&_lock);
}

- (void)tick:(id)sender {
  os_unfair_lock_lock(&_lock);
  _frameReady = YES;
  [self wakeLocked:NO];
}

- (void)close {
  os_unfair_lock_lock(&_lock);
  _closed = YES;
  _callback = NULL;
  os_unfair_lock_unlock(&_lock);
  [self.link invalidate];
  self.link = nil;
  self.window.delegate = nil;
  [self.window close];
  self.window = nil;
}

- (BOOL)windowShouldClose:(NSWindow*)sender {
  // Dart decides, and closes the window itself.
  [self push:SN_EVENT_CLOSE a:0 b:0 c:0 d:0];
  return NO;
}

- (void)focus:(BOOL)focused {
  os_unfair_lock_lock(&_lock);
  _focused = focused;
  os_unfair_lock_unlock(&_lock);
  [self push:SN_EVENT_FOCUS a:focused b:0 c:0 d:0];
}

- (void)windowDidBecomeKey:(NSNotification*)notification {
  [self focus:YES];
}

- (void)windowDidResignKey:(NSNotification*)notification {
  [self focus:NO];
}

- (void)minimize:(BOOL)minimized {
  os_unfair_lock_lock(&_lock);
  _minimized = minimized;
  uint32_t width = _width;
  uint32_t height = _height;
  uint32_t dotsPerInch = _dotsPerInch;
  os_unfair_lock_unlock(&_lock);
  [self push:SN_EVENT_RESIZE a:width b:height c:dotsPerInch d:minimized];
}

- (void)windowDidMiniaturize:(NSNotification*)notification {
  [self minimize:YES];
}

- (void)windowDidDeminiaturize:(NSNotification*)notification {
  [self minimize:NO];
}

- (void)windowDidChangeBackingProperties:(NSNotification*)notification {
  [self measure];
}
@end

@implementation SNView
- (CALayer*)makeBackingLayer {
  return [CAMetalLayer layer];
}

- (BOOL)isFlipped {
  return YES;
}

- (BOOL)acceptsFirstResponder {
  return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self.owner measure];
}

// Where an event happened, in pixels from the view's top left.
- (void)place:(NSEvent*)event x:(uint32_t*)x y:(uint32_t*)y {
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  CGFloat scale = self.window.backingScaleFactor;
  *x = (uint32_t)(int32_t)lround(point.x * scale);
  *y = (uint32_t)(int32_t)lround(point.y * scale);
}

- (void)moved:(NSEvent*)event {
  uint32_t x, y;
  [self place:event x:&x y:&y];
  [self.owner push:SN_EVENT_POINTER_MOVE a:x b:y c:0 d:0];
}

- (void)button:(uint32_t)button down:(BOOL)down event:(NSEvent*)event {
  uint32_t x, y;
  [self place:event x:&x y:&y];
  [self.owner push:SN_EVENT_POINTER_BUTTON a:button b:down c:x d:y];
}

- (void)mouseMoved:(NSEvent*)event {
  [self moved:event];
}

- (void)mouseDragged:(NSEvent*)event {
  [self moved:event];
}

- (void)rightMouseDragged:(NSEvent*)event {
  [self moved:event];
}

- (void)otherMouseDragged:(NSEvent*)event {
  [self moved:event];
}

- (void)mouseDown:(NSEvent*)event {
  [self button:0 down:YES event:event];
}

- (void)mouseUp:(NSEvent*)event {
  [self button:0 down:NO event:event];
}

- (void)rightMouseDown:(NSEvent*)event {
  [self button:1 down:YES event:event];
}

- (void)rightMouseUp:(NSEvent*)event {
  [self button:1 down:NO event:event];
}

- (void)otherMouseDown:(NSEvent*)event {
  if (event.buttonNumber == 2)
    [self button:2 down:YES event:event];
}

- (void)otherMouseUp:(NSEvent*)event {
  if (event.buttonNumber == 2)
    [self button:2 down:NO event:event];
}

- (void)scrollWheel:(NSEvent*)event {
  uint32_t x, y;
  [self place:event x:&x y:&y];
  // A step is 120 and stands for 100 points, positive away from the user
  // and to the right. A trackpad reports points and a wheel lines, which
  // count as 40 points each.
  CGFloat step = 120.0 / 100.0 * (event.hasPreciseScrollingDeltas ? 1 : 40);
  int32_t horizontal = (int32_t)lround(-event.scrollingDeltaX * step);
  int32_t vertical = (int32_t)lround(event.scrollingDeltaY * step);
  if (horizontal == 0 && vertical == 0)
    return;
  [self.owner push:SN_EVENT_SCROLL
                 a:(uint32_t)horizontal
                 b:(uint32_t)vertical
                 c:x
                 d:y];
}

// TODO(native-text-input): take text through NSTextInputClient, so input
// methods and dead keys compose.
- (void)keyDown:(NSEvent*)event {
  [self.owner push:SN_EVENT_KEY
                 a:1
                 b:event.keyCode
                 c:event.keyCode
                 d:event.isARepeat];
  NSEventModifierFlags held = event.modifierFlags;
  if (held & (NSEventModifierFlagCommand | NSEventModifierFlagControl))
    return;
  NSString* typed = event.characters;
  for (NSUInteger i = 0; i < typed.length; i++) {
    unichar unit = [typed characterAtIndex:i];
    // Arrows and function keys report characters in a private range.
    if (unit < 0x20 || unit == 0x7F || (unit >= 0xF700 && unit <= 0xF8FF)) {
      continue;
    }
    [self.owner push:SN_EVENT_TEXT a:unit b:0 c:0 d:0];
  }
}

- (void)keyUp:(NSEvent*)event {
  [self.owner push:SN_EVENT_KEY a:0 b:event.keyCode c:event.keyCode d:0];
}

// A modifier key reports only that the held set changed, so whether it went
// down is read from its own bit.
- (void)flagsChanged:(NSEvent*)event {
  NSEventModifierFlags bit = 0;
  switch (event.keyCode) {
    case 56:
    case 60:
      bit = NSEventModifierFlagShift;
      break;
    case 59:
    case 62:
      bit = NSEventModifierFlagControl;
      break;
    case 58:
    case 61:
      bit = NSEventModifierFlagOption;
      break;
    case 55:
    case 54:
      bit = NSEventModifierFlagCommand;
      break;
    case 57:
      bit = NSEventModifierFlagCapsLock;
      break;
    default:
      return;
  }
  [self.owner push:SN_EVENT_KEY
                 a:(event.modifierFlags & bit) != 0
                 b:event.keyCode
                 c:event.keyCode
                 d:0];
}
@end

// The menu's Quit asks every window to close, which leaves the decision to
// Dart as the close button does.
@interface SNApplicationTarget : NSObject
- (void)quit:(id)sender;
@end

// Every open window, on the main thread only.
static NSMutableArray<SNWindow*>* g_windows;
static SNApplicationTarget* g_target;

@implementation SNApplicationTarget
- (void)quit:(id)sender {
  for (SNWindow* window in g_windows) {
    [window push:SN_EVENT_CLOSE a:0 b:0 c:0 d:0];
  }
}
@end

// Whether windows open without taking focus, which tools ask for so a test
// does not interrupt whoever is at the machine.
static BOOL OpensInBackground(void) {
  const char* value = getenv("SCENE_NATIVE_WINDOW_BACKGROUND");
  return value != NULL && value[0] == '1';
}

// Makes the process an application with a menu. Main thread only.
static void SetUpApplication(void) {
  if (g_windows != nil)
    return;
  g_windows = [NSMutableArray array];
  g_target = [[SNApplicationTarget alloc] init];
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:OpensInBackground()
                                 ? NSApplicationActivationPolicyAccessory
                                 : NSApplicationActivationPolicyRegular];
  NSMenu* bar = [[NSMenu alloc] init];
  NSMenuItem* application = [[NSMenuItem alloc] init];
  [bar addItem:application];
  NSMenu* menu = [[NSMenu alloc] init];
  NSMenuItem* quit = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                                action:@selector(quit:)
                                         keyEquivalent:@"q"];
  quit.target = g_target;
  [menu addItem:quit];
  application.submenu = menu;
  NSApp.mainMenu = bar;
}

enum { kLoopIdle, kLoopStarting, kLoopRunning, kLoopStopping };

static pthread_mutex_t g_loopLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_loopChanged = PTHREAD_COND_INITIALIZER;
static int g_loop = kLoopIdle;
static struct sigaction g_previousAction;

static void SetLoop(int state) {
  pthread_mutex_lock(&g_loopLock);
  g_loop = state;
  pthread_cond_broadcast(&g_loopChanged);
  pthread_mutex_unlock(&g_loopLock);
}

// Runs the application's event loop on the thread a signal interrupted,
// until the last window closes. See TakeMainThread.
static void RunLoopOnMainThread(int signal) {
  sigaction(SIGURG, &g_previousAction, NULL);
  if (!pthread_main_np()) {
    SetLoop(kLoopIdle);
    return;
  }
  @autoreleasepool {
    SetUpApplication();
    SetLoop(kLoopRunning);
    [NSApp run];
  }
  SetLoop(kLoopIdle);
}

// Gets the application's event loop running on the main thread, and returns
// a message when it cannot.
//
// AppKit only works on the thread the process started on. The Dart SDK's
// runtime runs Dart on another thread and parks the main one, waiting
// without a lock held for the program to end, and offers no way to give it
// work. A signal aimed at that thread is the one thing that reaches it, so
// its handler runs the loop. The handler returns once the last window
// closes, and the thread goes back to its wait, which is how the process
// still ends when Dart does. An isolate that dies with a window open can no
// longer close it, so Dart watches for that and ends the process itself.
//
// TODO(native-launcher): a launcher of our own that starts Dart with the
// main thread kept for the application would need none of this.
static NSString* TakeMainThread(void) {
  if (pthread_main_np()) {
    // Dart runs on the main thread, so whoever runs it there runs events.
    // TODO(native-window-main-thread-host): not tried on such a host.
    SetUpApplication();
    return nil;
  }
  pthread_mutex_lock(&g_loopLock);
  while (g_loop == kLoopStopping) {
    pthread_cond_wait(&g_loopChanged, &g_loopLock);
  }
  if (g_loop == kLoopRunning) {
    pthread_mutex_unlock(&g_loopLock);
    return nil;
  }

  // The main thread is the first the process made.
  pthread_t main = NULL;
  thread_act_array_t threads = NULL;
  mach_msg_type_number_t count = 0;
  if (task_threads(mach_task_self(), &threads, &count) == KERN_SUCCESS) {
    if (count > 0)
      main = pthread_from_mach_thread_np(threads[0]);
    for (mach_msg_type_number_t i = 0; i < count; i++) {
      mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads,
                  count * sizeof(thread_act_t));
  }
  // Nothing else listens for this signal, and it is ignored by default.
  struct sigaction action = {0};
  action.sa_handler = RunLoopOnMainThread;
  sigemptyset(&action.sa_mask);
  sigaction(SIGURG, &action, &g_previousAction);
  g_loop = kLoopStarting;
  BOOL sent = main != NULL && pthread_kill(main, SIGURG) == 0;
  struct timespec patience = {.tv_sec = 5};
  while (sent && g_loop == kLoopStarting) {
    if (pthread_cond_timedwait_relative_np(&g_loopChanged, &g_loopLock,
                                           &patience) != 0) {
      break;
    }
  }
  BOOL running = g_loop == kLoopRunning;
  if (!running) {
    g_loop = kLoopIdle;
    sigaction(SIGURG, &g_previousAction, NULL);
  }
  pthread_mutex_unlock(&g_loopLock);
  return running ? nil
                 : @"A window needs the process's main thread, which is busy. "
                   @"Run under the Dart SDK's own runtime, or one that runs "
                   @"Dart on the main thread.";
}

// Runs block on the main thread and waits for it. Does nothing where no
// event loop is running there to take it, when no window is open either.
// Only the isolate that owns the windows calls in, one call at a time, so
// the loop cannot stop between the look and the call.
static void OnMainThread(dispatch_block_t block) {
  if (pthread_main_np()) {
    block();
    return;
  }
  pthread_mutex_lock(&g_loopLock);
  BOOL running = g_loop == kLoopRunning;
  pthread_mutex_unlock(&g_loopLock);
  if (running)
    dispatch_sync(dispatch_get_main_queue(), block);
}

// Ends the event loop this shim started once nothing is left to show. Main
// thread only.
static void ReleaseMainThreadIfUnused(void) {
  if (g_windows.count > 0)
    return;
  pthread_mutex_lock(&g_loopLock);
  BOOL stop = g_loop == kLoopRunning;
  if (stop)
    g_loop = kLoopStopping;
  pthread_mutex_unlock(&g_loopLock);
  if (!stop)
    return;
  [NSApp stop:nil];
  // The loop only looks at whether to stop after an event.
  [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                      location:NSZeroPoint
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:0
                                       context:nil
                                       subtype:0
                                         data1:0
                                         data2:0]
           atStart:YES];
}

static void CloseWindowsOf(void* device) {
  OnMainThread(^{
    for (SNWindow* window in [g_windows copy]) {
      if (window.owner != device)
        continue;
      [window close];
      [g_windows removeObject:window];
    }
    ReleaseMainThreadIfUnused();
  });
}

uint32_t sn_window_create(void* device,
                          const char* title,
                          uint32_t width,
                          uint32_t height,
                          char* error,
                          uint32_t error_capacity) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    NSString* failure = TakeMainThread();
    if (failure != nil) {
      SetError(error, error_capacity, failure);
      return 0;
    }
    NSString* name = [NSString stringWithUTF8String:title] ?: @"";
    SNWindow* window = [[SNWindow alloc] init];
    window.owner = device;
    OnMainThread(^{
      NSRect frame = NSMakeRect(0, 0, width, height);
      NSWindow* native = [[NSWindow alloc]
          initWithContentRect:frame
                    styleMask:NSWindowStyleMaskTitled |
                              NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable |
                              NSWindowStyleMaskResizable
                      backing:NSBackingStoreBuffered
                        defer:NO];
      native.releasedWhenClosed = NO;
      native.title = name;
      native.acceptsMouseMovedEvents = YES;
      SNView* view = [[SNView alloc] initWithFrame:frame];
      view.owner = window;
      view.wantsLayer = YES;
      CAMetalLayer* layer = (CAMetalLayer*)view.layer;
      layer.device = d.device;
      layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
      layer.framebufferOnly = YES;
      layer.opaque = YES;
      // The engine's frames are encoded for an sRGB display.
      CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
      layer.colorspace = colors;
      CGColorSpaceRelease(colors);
      window.window = native;
      window.view = view;
      window.layer = layer;
      native.contentView = view;
      native.delegate = window;
      [native makeFirstResponder:view];
      [native center];
      [window measure];
      if (@available(macOS 14.0, *)) {
        CADisplayLink* link = [view displayLinkWithTarget:window
                                                 selector:@selector(tick:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        window.link = link;
      } else {
        // TODO(native-window-metal-pacing): follow the display's own rate
        // on systems older than macOS 14.
        NSTimer* timer = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                                 target:window
                                               selector:@selector(tick:)
                                               userInfo:nil
                                                repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        window.link = timer;
      }
      [g_windows addObject:window];
      if (OpensInBackground()) {
        [native orderFrontRegardless];
      } else {
        [native makeKeyAndOrderFront:nil];
        if (@available(macOS 14.0, *)) {
          [NSApp activate];
        } else {
          [NSApp activateIgnoringOtherApps:YES];
        }
      }
    });
    return [d.windows add:window];
  }
}

void sn_window_destroy(void* device, uint32_t window) {
  @autoreleasepool {
    SNDevice* d = Device(device);
    SNWindow* found = [d.windows get:window];
    if (found == nil)
      return;
    [d.windows remove:window];
    OnMainThread(^{
      [found close];
      [g_windows removeObject:found];
      ReleaseMainThreadIfUnused();
    });
  }
}

void sn_window_metrics(void* device, uint32_t window, uint32_t* out) {
  @autoreleasepool {
    SNWindow* found = [Device(device).windows get:window];
    if (found == nil) {
      memset(out, 0, 6 * sizeof(uint32_t));
      return;
    }
    [found readMetrics:out];
  }
}

uint32_t sn_window_poll(void* device,
                        uint32_t window,
                        uint32_t* out,
                        uint32_t capacity) {
  @autoreleasepool {
    return [[Device(device).windows get:window] poll:out capacity:capacity];
  }
}

void sn_window_wait(void* device,
                    uint32_t window,
                    sn_completion_fn callback,
                    uint64_t token) {
  @autoreleasepool {
    [[Device(device).windows get:window] wait:callback token:token];
  }
}

// Draws the texture into the window, pixel for pixel from the top left, as
// a triangle that covers it.
static NSString* const kPresentSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "struct Covered { float4 position [[position]]; };\n"
     "vertex Covered sn_present_vertex(uint id [[vertex_id]]) {\n"
     "  Covered out;\n"
     "  float2 corner = float2((id << 1) & 2, id & 2);\n"
     "  out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);\n"
     "  return out;\n"
     "}\n"
     "fragment float4 sn_present_fragment(\n"
     "    Covered in [[stage_in]],\n"
     "    texture2d<float> source [[texture(0)]]) {\n"
     "  uint2 at = uint2(in.position.xy);\n"
     "  if (at.x >= source.get_width() || at.y >= source.get_height()) {\n"
     "    return float4(0.0, 0.0, 0.0, 1.0);\n"
     "  }\n"
     "  return float4(source.read(at).rgb, 1.0);\n"
     "}\n";

static NSString* Present(SNDevice* d,
                         id<MTLCommandBuffer> commands,
                         uint32_t windowHandle,
                         uint32_t textureHandle) {
  SNWindow* window = [d.windows get:windowHandle];
  id<MTLTexture> texture = [d.textures get:textureHandle];
  if (window == nil || texture == nil) {
    return @"A present names a missing window or texture.";
  }
  if (texture.textureType != MTLTextureType2D) {
    return @"A window shows only a flat texture.";
  }
  if (d.presentPipeline == nil) {
    NSError* problem = nil;
    id<MTLLibrary> library = [d.device newLibraryWithSource:kPresentSource
                                                    options:nil
                                                      error:&problem];
    MTLRenderPipelineDescriptor* descriptor =
        [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.vertexFunction =
        [library newFunctionWithName:@"sn_present_vertex"];
    descriptor.fragmentFunction =
        [library newFunctionWithName:@"sn_present_fragment"];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    if (library != nil) {
      d.presentPipeline =
          [d.device newRenderPipelineStateWithDescriptor:descriptor
                                                   error:&problem];
    }
    if (d.presentPipeline == nil) {
      return [NSString
          stringWithFormat:@"The window's own shader did not compile. %@",
                           problem.localizedDescription];
    }
  }
  // None is free while the window is hidden, and the frame is then dropped.
  id<CAMetalDrawable> drawable = [window.layer nextDrawable];
  if (drawable == nil)
    return nil;
  MTLRenderPassDescriptor* pass =
      [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> encoder =
      [commands renderCommandEncoderWithDescriptor:pass];
  [encoder setRenderPipelineState:d.presentPipeline];
  [encoder setFragmentTexture:texture atIndex:0];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [encoder endEncoding];
  [commands presentDrawable:drawable];
  [window presented];
  return nil;
}

#else  // !TARGET_OS_OSX

// TODO(native-window-ios): show the engine's frames in a view on iOS.
static void CloseWindowsOf(void* device) {
  (void)device;
}

static NSString* Present(SNDevice* d,
                         id<MTLCommandBuffer> commands,
                         uint32_t window,
                         uint32_t texture) {
  (void)d;
  (void)commands;
  (void)window;
  (void)texture;
  return @"The Metal shim has no window on this platform yet.";
}

uint32_t sn_window_create(void* device,
                          const char* title,
                          uint32_t width,
                          uint32_t height,
                          char* error,
                          uint32_t error_capacity) {
  (void)device;
  (void)title;
  (void)width;
  (void)height;
  SetError(error, error_capacity,
           @"The Metal shim has no window on this platform yet.");
  return 0;
}

void sn_window_destroy(void* device, uint32_t window) {
  (void)device;
  (void)window;
}

void sn_window_metrics(void* device, uint32_t window, uint32_t* out) {
  (void)device;
  (void)window;
  memset(out, 0, 6 * sizeof(uint32_t));
}

uint32_t sn_window_poll(void* device,
                        uint32_t window,
                        uint32_t* out,
                        uint32_t capacity) {
  (void)device;
  (void)window;
  (void)out;
  (void)capacity;
  return 0;
}

void sn_window_wait(void* device,
                    uint32_t window,
                    sn_completion_fn callback,
                    uint64_t token) {
  (void)device;
  (void)window;
  (void)callback;
  (void)token;
}

#endif  // TARGET_OS_OSX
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
          opcode != SN_OP_PRESENT && render == nil) {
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
        case SN_OP_PRESENT:
          [render endEncoding];
          render = nil;
          failure = Present(d, commands, a[0], a[1]);
          break;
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
