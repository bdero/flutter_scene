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

#define SN_ABI_VERSION 5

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
  // window, texture. Shows the texture in the window at the display's next
  // refresh. Pixels map one to one from the top left.
  SN_OP_PRESENT = 18,
};

// Texture usage bits.
enum {
  SN_USAGE_RENDER_TARGET = 1,
  SN_USAGE_SHADER_READ = 2,
  SN_USAGE_SHADER_WRITE = 4,
};

// Shader stages, in sn_shader_create, SN_OP_SET_UNIFORM and
// SN_OP_SET_TEXTURE.
enum { SN_STAGE_VERTEX = 0, SN_STAGE_FRAGMENT = 1, SN_STAGE_COMPUTE = 2 };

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

// Compiles source for stage, one of SN_STAGE_*, and returns its entry point,
// or 0 with a message in error. source is Metal Shading Language for Metal,
// SPIR-V for Vulkan and HLSL for Direct3D 11.
SN_EXPORT uint32_t sn_shader_create(void* device, const uint8_t* source,
                                    uint64_t length, uint32_t stage,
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

// A window event is five words, its kind and four values.
enum {
  // width, height, dots per inch, minimized.
  SN_EVENT_RESIZE = 1,
  SN_EVENT_CLOSE = 2,
  // focused.
  SN_EVENT_FOCUS = 3,
  // down, the platform's key code, scan code, repeat.
  SN_EVENT_KEY = 4,
  // A UTF-16 code unit of typed text.
  SN_EVENT_TEXT = 5,
  // x, y, in pixels from the top left, as signed values.
  SN_EVENT_POINTER_MOVE = 6,
  // button (0 left, 1 right, 2 middle), down, x, y.
  SN_EVENT_POINTER_BUTTON = 7,
  // Horizontal and vertical wheel steps in 120ths, signed, then x, y.
  SN_EVENT_SCROLL = 8,
};

#define SN_EVENT_WORDS 5

// Opens a window the device presents to, sized in logical pixels. Returns 0
// with a message in error where the shim has no window yet.
SN_EXPORT uint32_t sn_window_create(void* device, const char* title,
                                    uint32_t width, uint32_t height,
                                    char* error, uint32_t error_capacity);
// Closes the window. A pending sn_window_wait never calls back.
SN_EXPORT void sn_window_destroy(void* device, uint32_t window);
// out: width and height of the drawable in pixels, dots per inch, focused,
// whether the display can take a frame, minimized.
SN_EXPORT void sn_window_metrics(void* device, uint32_t window, uint32_t* out);
// Moves queued events into out, whole events only, and returns the words
// written.
SN_EXPORT uint32_t sn_window_poll(void* device, uint32_t window, uint32_t* out,
                                  uint32_t capacity);
// Calls back once, when the display can take another frame or an event is
// queued, whichever comes first.
SN_EXPORT void sn_window_wait(void* device, uint32_t window,
                              sn_completion_fn callback, uint64_t token);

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
