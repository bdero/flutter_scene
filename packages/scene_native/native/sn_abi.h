// The C ABI between scene_native's Dart backend and a graphics shim.
//
// Creation calls are plain functions. Everything a command buffer does is a
// record in a stream of little-endian 32-bit words, run by one sn_submit. A
// record starts with a header word, the opcode in the low 16 bits and the
// record's length in words (header included) in the high 16. A 64-bit value
// is two words, low then high. Floats are IEEE 754 single precision.
//
// Enumerated values are the indices of the matching Dart enums in
// scene_core's GPU interface. Handles are nonzero, and zero means none.
#ifndef SN_ABI_H_
#define SN_ABI_H_

#include <stdint.h>

#if defined(_WIN32)
#define SN_EXPORT __declspec(dllexport)
#else
#define SN_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define SN_ABI_VERSION 3

// What sn_api returns.
enum { SN_API_METAL = 1, SN_API_VULKAN = 2, SN_API_D3D11 = 3 };

// Stream opcodes.
enum {
  SN_OP_BEGIN_RENDER_PASS = 1,
  SN_OP_END_PASS = 2,
  SN_OP_SET_PIPELINE = 3,
  SN_OP_SET_DEPTH_STENCIL = 4,
  SN_OP_SET_VERTEX_BUFFER = 5,
  SN_OP_SET_INDEX_BUFFER = 6,
  SN_OP_SET_UNIFORM = 7,
  SN_OP_SET_TEXTURE = 8,
  SN_OP_SET_VIEWPORT = 9,
  SN_OP_SET_SCISSOR = 10,
  SN_OP_SET_CULL_MODE = 11,
  SN_OP_SET_WINDING = 12,
  SN_OP_SET_POLYGON_MODE = 13,
  SN_OP_SET_STENCIL_REFERENCE = 14,
  SN_OP_DRAW = 15,
  SN_OP_DRAW_INDEXED = 16,
  SN_OP_COPY_BUFFER_TO_TEXTURE = 17,
};

// Texture usage bits.
enum {
  SN_USAGE_RENDER_TARGET = 1,
  SN_USAGE_SHADER_READ = 2,
  SN_USAGE_SHADER_WRITE = 4,
};

// Shader stages in SN_OP_SET_UNIFORM and SN_OP_SET_TEXTURE.
enum { SN_STAGE_VERTEX = 0, SN_STAGE_FRAGMENT = 1 };

// Reports the end of a submitted stream. status is 0 on success.
typedef void (*sn_completion_fn)(uint64_t token, int32_t status);

// Delivers a readback. bytes is owned by the receiver, which frees it with
// sn_free. status is 0 on success, and bytes is null otherwise.
typedef void (*sn_readback_fn)(uint64_t token, uint8_t* bytes, uint64_t length,
                               int32_t status);

SN_EXPORT uint32_t sn_abi_version(void);
// The graphics API this shim drives, one of SN_API_*.
SN_EXPORT uint32_t sn_api(void);
SN_EXPORT void sn_free(void* memory);

SN_EXPORT void* sn_device_create(void);
SN_EXPORT void sn_device_destroy(void* device);
// Copies the device name into out, truncated to capacity.
SN_EXPORT void sn_device_name(void* device, char* out, uint32_t capacity);

// Creates a buffer and stores the address of its memory in contents.
SN_EXPORT uint32_t sn_buffer_create(void* device, uint64_t size, void** contents);
SN_EXPORT void sn_buffer_release(void* device, uint32_t buffer);
// Uploads what was written to buffers since the last call. words: per range,
// the buffer, the offset and the length in bytes. Only a shim whose buffers
// are not the GPU's own memory does anything here, and sn_api tells which.
SN_EXPORT void sn_buffer_sync(void* device, const uint32_t* words, uint64_t count);

// words: type, format, width, height, depth or layers, mip levels, sample
// count, usage bits, storage mode.
SN_EXPORT uint32_t sn_texture_create(void* device, const uint32_t* words);
SN_EXPORT void sn_texture_release(void* device, uint32_t texture);
// Replaces one mip level of one slice with tightly packed texels.
SN_EXPORT int32_t sn_texture_write(void* device, uint32_t texture, uint32_t mip,
                         uint32_t slice, const uint8_t* bytes,
                         uint64_t length);
// Reads one mip level of one slice once everything submitted so far is done.
SN_EXPORT int32_t sn_texture_read(void* device, uint32_t texture, uint32_t mip,
                        uint32_t slice, sn_readback_fn callback,
                        uint64_t token);

// Compiles source and returns its entry point, or 0 with a message in error.
// source is Metal Shading Language for Metal and SPIR-V for the others.
SN_EXPORT uint32_t sn_shader_create(void* device, const uint8_t* source, uint64_t length,
                          const char* entrypoint, char* error,
                          uint32_t error_capacity);
SN_EXPORT void sn_shader_release(void* device, uint32_t shader);

// words: vertex shader, fragment shader, sample count, depth format, stencil
// format, topology class (0 triangles, 1 lines, 2 points), polygon mode,
// color count, then per color (format, blend enabled, source color,
// destination color, color operation, source alpha, destination alpha, alpha
// operation), then buffer count and per buffer (index, stride, step mode),
// then attribute count and per attribute (location, format, offset, buffer
// index), then uniform block count and per block (index, stage, size), then
// texture count and per texture (index, stage, texture type).
SN_EXPORT uint32_t sn_render_pipeline_create(void* device, const uint32_t* words,
                                   char* error, uint32_t error_capacity);
SN_EXPORT void sn_render_pipeline_release(void* device, uint32_t pipeline);

// Runs a stream. Returns 0 when it was committed, and callback then fires
// once. A nonzero return leaves a message in error and never calls back.
// callback may be null when nobody waits for the stream to finish.
SN_EXPORT int32_t sn_submit(void* device, const uint32_t* words, uint64_t count,
                  sn_completion_fn callback, uint64_t token, char* error,
                  uint32_t error_capacity);

#ifdef __cplusplus
}
#endif

#endif  // SN_ABI_H_
