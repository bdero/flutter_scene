// Standalone control for stress_scenes/lib/draw_calls.dart. Only Metal and
// Foundation are required. No shader bundle, command stream or engine.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <pthread/qos.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {
constexpr int kWidth = 1600, kHeight = 1000, kDepth = 3;
constexpr int kColumns = kWidth / 4, kMaxDraws = kColumns * (kHeight / 4);
constexpr int kSlot = 30;
constexpr auto kFormat = MTLPixelFormatRGBA8Unorm;
struct Workload {
  int draws, warmup, frames;
};
constexpr Workload kCases[] = {
    {100, 30, 180}, {300, 30, 180}, {1000, 20, 120}, {3000, 15, 90},
    {10000, 10, 48}, {30000, 6, 24}, {100000, 4, 12},
};

// Same attributes, interpolant and fragment output as shaders/draw.{vert,frag}.
constexpr char kShaders[] = R"metal(
#include <metal_stdlib>
using namespace metal;
struct Vertex { float4 position [[attribute(0)]]; };
struct Varyings {
  float4 position [[position]];
  float brightness [[user(locn0)]];
};
vertex Varyings draw_vertex(Vertex in [[stage_in]]) {
  return {float4(in.position.xy, 0.0, 1.0), in.position.z};
}
fragment float4 draw_fragment(Varyings in [[stage_in]]) {
  return float4(1.0, in.brightness, 0.0, 1.0);
}
)metal";

void require(bool ok, const char* message, NSError* error = nil) {
  if (ok) return;
  fprintf(stderr, "%s %s\n", message, error ? error.description.UTF8String : "");
  exit(1);
}

using Clock = std::chrono::steady_clock;
double elapsedUs(Clock::time_point start) {
  return std::chrono::duration<double, std::micro>(Clock::now() - start).count();
}

struct Sample {
  double cpuUs, loopUs, gpuUs;
};

struct Vertex {
  float x, y, brightness, padding;
};
static_assert(sizeof(Vertex) == 16);

class Renderer {
  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  id<MTLCommandQueue> queue = [device newCommandQueue];
  id<MTLRenderPipelineState> pipeline;
  id<MTLBuffer> vertices;
  id<MTLTexture> colors[kDepth];

 public:
  Renderer() {
    require(queue != nil, "Metal unavailable");
    NSError* error = nil;
    auto library = [device newLibraryWithSource:@(kShaders) options:nil error:&error];
    require(library != nil, "Shader compilation failed", error);
    auto layout = [MTLVertexDescriptor vertexDescriptor];
    layout.attributes[0].format = MTLVertexFormatFloat4;
    layout.attributes[0].bufferIndex = kSlot;
    layout.layouts[kSlot].stride = sizeof(Vertex);
    auto descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"draw_vertex"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"draw_fragment"];
    descriptor.vertexDescriptor = layout;
    descriptor.colorAttachments[0].pixelFormat = kFormat;
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    require(pipeline != nil, "Pipeline creation failed", error);

    auto texture = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kFormat
                        width:kWidth height:kHeight mipmapped:NO];
    texture.storageMode = MTLStorageModePrivate;
    texture.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    for (auto& color : colors) {
      color = [device newTextureWithDescriptor:texture];
      require(color != nil, "Texture allocation failed");
    }

    vertices = [device newBufferWithLength:kMaxDraws * 3 * sizeof(Vertex)
                                  options:MTLResourceStorageModeShared];
    require(vertices != nil, "Vertex allocation failed");
    auto data = static_cast<Vertex*>(vertices.contents);
    for (int i = 0; i < kMaxDraws; ++i) {
      int x = (i % kColumns) * 4, y = (i / kColumns) * 4;
      for (int j = 0; j < 3; ++j) {
        data[i * 3 + j] = {
            float((x + (j == 1 ? 3.5 : 0)) * 2 / kWidth - 1),
            float(1 - (y + (j == 2 ? 3.5 : 0)) * 2 / kHeight),
            (i % 4) / 4.f, 0};
      }
    }
  }

  double run(int draws, int frames, std::vector<Sample>& samples) {
    // Retire the oldest submission before reusing its render target.
    id<MTLCommandBuffer> pending[kDepth] = {};
    auto retire = [&](int frame) {
      auto cmd = pending[frame % kDepth];
      [cmd waitUntilCompleted];
      require(cmd.status == MTLCommandBufferStatusCompleted, "Draw failed", cmd.error);
      require(cmd.GPUStartTime > 0 && cmd.GPUEndTime >= cmd.GPUStartTime,
              "Missing GPU timestamps");
      samples[frame].gpuUs = (cmd.GPUEndTime - cmd.GPUStartTime) * 1e6;
      pending[frame % kDepth] = nil;
    };

    auto start = Clock::now();
    for (int i = 0; i < frames; ++i) {
      if (i >= kDepth) retire(i - kDepth);
      auto cpu = Clock::now();
      @autoreleasepool {
        auto cmd = [queue commandBuffer];
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        auto color = pass.colorAttachments[0];
        color.texture = colors[i % kDepth];
        color.loadAction = MTLLoadActionClear;
        color.clearColor = MTLClearColorMake(0, 0, 0, 1);
        color.storeAction = MTLStoreActionStore;
        auto encoder = [cmd renderCommandEncoderWithDescriptor:pass];
        require(encoder != nil, "Render encoder creation failed");
        auto loop = Clock::now();
        [encoder setRenderPipelineState:pipeline];
        [encoder setVertexBuffer:vertices offset:0 atIndex:kSlot];
        for (int j = 0; j < draws; ++j) {
          if (j) [encoder setVertexBufferOffset:j * 3 * sizeof(Vertex) atIndex:kSlot];
          [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0
                      vertexCount:3 instanceCount:1];
        }
        samples[i].loopUs = elapsedUs(loop);
        [encoder endEncoding];
        [cmd commit];
        pending[i % kDepth] = cmd;
      }
      samples[i].cpuUs = elapsedUs(cpu);
    }
    for (int i = std::max(0, frames - kDepth); i < frames; ++i) retire(i);
    return elapsedUs(start);
  }

  void capture(int frame, int draws, const char* prefix) {
    constexpr int bytes = kWidth * kHeight * 4;
    auto buffer = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    require(buffer != nil, "Readback allocation failed");
    auto cmd = [queue commandBuffer];
    auto blit = [cmd blitCommandEncoder];
    [blit copyFromTexture:colors[frame % kDepth] sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kWidth, kHeight, 1)
                 toBuffer:buffer destinationOffset:0 destinationBytesPerRow:kWidth * 4
       destinationBytesPerImage:bytes];
    [blit endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    require(cmd.status == MTLCommandBufferStatusCompleted, "Readback failed", cmd.error);
    auto path = [NSString stringWithFormat:@"%s-%d.rgba", prefix, draws];
    auto data = [NSData dataWithBytes:buffer.contents length:bytes];
    require([data writeToFile:path atomically:NO], "Cannot save readback");
  }
};
}  // namespace

int main() {
  @autoreleasepool {
    require(pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) == 0,
            "Cannot set frame priority");
    Renderer renderer;
    for (auto [draws, warmup, frames] : kCases) {
      @autoreleasepool {
        std::vector<Sample> samples(std::max(frames, warmup));
        renderer.run(draws, warmup, samples);
        double total = renderer.run(draws, frames, samples);
        if (auto prefix = getenv("DRAW_CAPTURE")) renderer.capture(frames - 1, draws, prefix);
        printf("DRAWS {\"path\":\"metal\",\"draws\":%d,\"warmup\":%d,\"frames\":%d,"
               "\"depth\":%d,\"elapsedUs\":%.3f,\"samples\":[",
               draws, warmup, frames, kDepth, total);
        for (int i = 0; i < frames; ++i) {
          auto s = samples[i];
          printf("%s{\"cpuUs\":%.3f,\"loopUs\":%.3f,\"gpuUs\":%.3f}",
                 i ? "," : "", s.cpuUs, s.loopUs, s.gpuUs);
        }
        puts("]}");
      }
    }
  }
}
