#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cstdint>

// Private ABI shared with native_commands.dart. The version is in the symbol.
// Only the Dart encoder constructs packets. Pointers are borrowed for this call.
namespace {
enum Op : uint32_t {
  Vertex, Fragment, VertexOffset, FragmentOffset, Draw, Indexed16, Indexed32
};

struct Packet {
  uint32_t op;
  uint32_t slotOrPrimitive;
  uintptr_t resource;
  uint64_t offset;
  uint32_t count;
  uint32_t instances;
};
static_assert(sizeof(Packet) == 32 && sizeof(void*) == 8);
}  // namespace

extern "C" int scene_metal_encode_v1(void* encoder, const Packet* packets,
                                     uint32_t length) {
  if (!encoder || !packets) return -1;
  @try {
    id<MTLRenderCommandEncoder> pass = (__bridge id<MTLRenderCommandEncoder>)encoder;
    for (uint32_t i = 0; i < length; ++i) {
      const auto& p = packets[i];
      const auto arg = p.slotOrPrimitive;
      if (p.op <= FragmentOffset) {
        if (arg > 30) return -2;
        if (p.op <= Fragment) {
          __unsafe_unretained id<MTLBuffer> buffer =
              (__bridge id<MTLBuffer>)(void*)p.resource;
          if (!buffer || p.offset >= buffer.length) return -3;
          if (p.op == Vertex) {
            [pass setVertexBuffer:buffer offset:p.offset atIndex:arg];
          } else {
            [pass setFragmentBuffer:buffer offset:p.offset atIndex:arg];
          }
        } else if (p.op == VertexOffset) {
          [pass setVertexBufferOffset:p.offset atIndex:arg];
        } else {
          [pass setFragmentBufferOffset:p.offset atIndex:arg];
        }
        continue;
      }

      if (arg > MTLPrimitiveTypeTriangleStrip) return -4;
      auto primitive = static_cast<MTLPrimitiveType>(arg);
      if (p.op == Draw) {
        [pass drawPrimitives:primitive vertexStart:0 vertexCount:p.count
               instanceCount:p.instances];
      } else if (p.op == Indexed16 || p.op == Indexed32) {
        __unsafe_unretained id<MTLBuffer> buffer =
            (__bridge id<MTLBuffer>)(void*)p.resource;
        const uint64_t stride = p.op == Indexed16 ? 2 : 4;
        if (!buffer || p.offset % stride || p.offset > buffer.length ||
            p.count > (buffer.length - p.offset) / stride) return -5;
        [pass drawIndexedPrimitives:primitive
                         indexCount:p.count
                          indexType:p.op == Indexed16 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32
                        indexBuffer:buffer
                  indexBufferOffset:p.offset
                      instanceCount:p.instances];
      } else {
        return -6;
      }
    }
    return 0;
  } @catch (NSException* exception) {
    NSLog(@"scene_metal: %@", exception);
    return -7;
  }
}
