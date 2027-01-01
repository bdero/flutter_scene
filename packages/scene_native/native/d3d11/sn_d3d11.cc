// The Direct3D 11 shim for scene_native. See ../sn_abi.h for the contract.
//
// Direct3D 11 runs on every Windows machine, including the software
// rasterizer Windows ships, which is what makes it the first Windows
// backend. It needs the 11.1 context for constant buffer ranges.
//
// A buffer's memory cannot stay mapped here, so each buffer keeps a copy in
// ordinary memory that Dart writes, and sn_buffer_sync uploads what changed
// before a stream runs. Shaders arrive as SPIR-V and are translated to HLSL
// by SPIRV-Cross, then compiled. The compiler is slow, so its output is kept
// on disk.
//
// Clip space needs no adjustment. Direct3D's Y points up and its depth runs
// from 0 to 1, as the engine's does.

#define UNICODE
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>

#include <d3d10_1.h>
#include <d3d11_1.h>
#include <d3d11sdklayers.h>
#include <d3dcompiler.h>
#include <dxgi1_3.h>
#include <windowsx.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cfloat>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <future>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "spirv_hlsl.hpp"

#include "../sn_abi.h"

using Microsoft::WRL::ComPtr;

namespace {

constexpr uint32_t kMaxBindings = 128;
constexpr uint32_t kMaxStreams = 16;
// Constant buffer ranges are bound in units of 16 constants of 16 bytes.
constexpr uint32_t kConstantRange = 256;
constexpr uint32_t kCacheVersion = 2;

void SetError(char* out, uint32_t capacity, const std::string& message) {
  if (out == nullptr || capacity == 0)
    return;
  std::snprintf(out, capacity, "%s", message.c_str());
}

// Slots of owned objects addressed by handles that carry a generation, so a
// handle used after release resolves to null.
template <typename T>
class Table {
 public:
  uint32_t Add(std::shared_ptr<T> object) {
    uint32_t index;
    if (!free_.empty()) {
      index = free_.back();
      free_.pop_back();
      slots_[index] = std::move(object);
    } else {
      index = static_cast<uint32_t>(slots_.size());
      slots_.push_back(std::move(object));
      generations_.push_back(0);
    }
    return (static_cast<uint32_t>(generations_[index]) << 24) | (index + 1);
  }

  std::shared_ptr<T> Get(uint32_t handle) const {
    uint32_t slot = handle & 0xFFFFFF;
    if (slot == 0 || slot > slots_.size())
      return nullptr;
    if (generations_[slot - 1] != static_cast<uint8_t>(handle >> 24)) {
      return nullptr;
    }
    return slots_[slot - 1];
  }

  void Remove(uint32_t handle) {
    if (Get(handle) == nullptr)
      return;
    uint32_t index = (handle & 0xFFFFFF) - 1;
    generations_[index]++;
    free_.push_back(index);
    slots_[index] = nullptr;
  }

 private:
  std::vector<std::shared_ptr<T>> slots_;
  std::vector<uint8_t> generations_;
  std::vector<uint32_t> free_;
};

struct Buffer {
  ~Buffer() { std::free(shadow); }
  // What Dart writes. Padded to a whole constant buffer range.
  uint8_t* shadow = nullptr;
  uint64_t size = 0;
  uint32_t padded = 0;
  // Direct3D keeps constant buffers apart from every other kind, so a
  // buffer gets one object per way it has been bound.
  ComPtr<ID3D11Buffer> geometry;
  ComPtr<ID3D11Buffer> constants;
};

struct Texture {
  ComPtr<ID3D11Resource> resource;
  DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
  // The formats depth is drawn and sampled through.
  DXGI_FORMAT target_format = DXGI_FORMAT_UNKNOWN;
  DXGI_FORMAT sample_format = DXGI_FORMAT_UNKNOWN;
  uint32_t type = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t depth = 1;
  uint32_t layers = 1;
  uint32_t mips = 1;
  uint32_t samples = 1;
  uint32_t texel = 0;
  bool is_depth = false;
  ComPtr<ID3D11ShaderResourceView> sampled;
  std::unordered_map<uint64_t, ComPtr<ID3D11RenderTargetView>> color_views;
  std::unordered_map<uint64_t, ComPtr<ID3D11DepthStencilView>> depth_views;
};

struct Shader {
  bool fragment = false;
  uint64_t hash = 0;
  // Binding number to register. Direct3D has 14 constant buffer slots and 16
  // sampler slots a stage, and the bundle's bindings run past both.
  std::map<uint32_t, uint32_t> constant_registers;
  std::map<uint32_t, uint32_t> texture_registers;

  // A vertex shader is compiled when it is created. Its bytecode is kept
  // for input layouts, and its outputs for the fragment shaders it meets.
  ComPtr<ID3D11VertexShader> vertex_shader;
  std::vector<uint8_t> bytecode;
  std::vector<std::string> outputs;

  // Direct3D matches a fragment shader's inputs to a vertex shader's
  // outputs by register, in the order each declares them, where the other
  // APIs match by location. So a fragment shader is compiled once for each
  // set of outputs it is paired with, keyed here by those outputs.
  std::vector<uint32_t> spirv;
  std::string hlsl;
  std::map<std::string, ComPtr<ID3D11PixelShader>> linked;
};

struct Binding {
  uint32_t index = 0;
  uint32_t stage = 0;
  uint32_t size = 0;
  bool texture = false;
};

struct Pipeline {
  std::shared_ptr<Shader> vertex;
  std::shared_ptr<Shader> fragment;
  ComPtr<ID3D11PixelShader> pixel_shader;
  ComPtr<ID3D11InputLayout> layout;
  ComPtr<ID3D11BlendState> blend;
  uint32_t polygon_mode = 0;
  uint32_t strides[kMaxStreams] = {};
  std::vector<Binding> bindings;
};

// A window and the swap chain the device presents to it through. The window
// lives on a thread of its own, which is the only one that touches it, and
// the swap chain belongs to the thread that submits.
struct Window {
  HWND hwnd = nullptr;
  std::thread thread;
  ComPtr<IDXGISwapChain1> swap_chain;
  UINT swap_flags = 0;
  uint32_t buffer_width = 0;
  uint32_t buffer_height = 0;
  std::atomic<uint32_t> width{0};
  std::atomic<uint32_t> height{0};
  std::atomic<uint32_t> dpi{96};
  std::atomic<bool> focused{false};
  std::atomic<bool> minimized{false};

  std::mutex mutex;
  std::vector<uint32_t> events;
  // Signaled each time the swap chain can take a frame, or null where the
  // system has no such signal and a present waits for the display itself.
  HANDLE frame_latency = nullptr;
  bool frame_ready = false;
  sn_completion_fn waiter = nullptr;
  uint64_t waiter_token = 0;
};

// A callback owed to Dart, made once the GPU has finished the work it
// reports. Dart takes callbacks from another thread only, so none is made
// inside a call.
struct Pending {
  // Set by Windows when the GPU is done, or null where the driver cannot,
  // and [query] is polled.
  HANDLE done = nullptr;
  ComPtr<ID3D11Query> query;
  sn_completion_fn completion = nullptr;
  sn_readback_fn readback = nullptr;
  uint64_t token = 0;
  uint8_t* bytes = nullptr;
  uint64_t length = 0;
};

struct Device {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext1> context;
  ComPtr<IDXGIDevice2> dxgi;
  // The debug layer's messages, when validation is on.
  ComPtr<ID3D11InfoQueue> messages;
  std::string name;
  std::wstring cache;
  Table<Buffer> buffers;
  Table<Texture> textures;
  Table<Shader> shaders;
  Table<Pipeline> pipelines;
  Table<Window> windows;
  std::unordered_map<uint32_t, ComPtr<ID3D11SamplerState>> samplers;
  std::map<std::vector<uint32_t>, ComPtr<ID3D11DepthStencilState>> depth_states;
  std::unordered_map<uint32_t, ComPtr<ID3D11RasterizerState>> raster_states;
  std::mutex mutex;
  std::condition_variable wake;
  std::deque<Pending> pending;
  std::thread reporter;
  bool closing = false;
};

void Report(Device* d, Pending pending) {
  {
    std::lock_guard<std::mutex> lock(d->mutex);
    d->pending.push_back(std::move(pending));
  }
  d->wake.notify_one();
}

// Prints what the debug layer said since the last call.
void PrintMessages(Device* d) {
  if (d->messages == nullptr)
    return;
  UINT64 count = d->messages->GetNumStoredMessages();
  for (UINT64 i = 0; i < count; i++) {
    SIZE_T size = 0;
    d->messages->GetMessage(i, nullptr, &size);
    std::vector<uint8_t> storage(size);
    D3D11_MESSAGE* message = reinterpret_cast<D3D11_MESSAGE*>(storage.data());
    if (FAILED(d->messages->GetMessage(i, message, &size)))
      continue;
    if (message->Severity > D3D11_MESSAGE_SEVERITY_WARNING)
      continue;
    std::fprintf(stderr, "scene_native d3d11: %.*s\n",
                 static_cast<int>(message->DescriptionByteLength),
                 message->pDescription);
  }
  d->messages->ClearStoredMessages();
  std::fflush(stderr);
}

// Makes each owed callback in order, each once the GPU has finished the
// work it reports.
void RunReporter(Device* d) {
  std::unique_lock<std::mutex> lock(d->mutex);
  for (;;) {
    d->wake.wait(lock, [d] { return d->closing || !d->pending.empty(); });
    if (d->pending.empty())
      return;
    Pending next = std::move(d->pending.front());
    d->pending.pop_front();
    lock.unlock();
    int32_t status = 0;
    if (next.done != nullptr) {
      if (WaitForSingleObject(next.done, 10000) != WAIT_OBJECT_0)
        status = 1;
      CloseHandle(next.done);
    } else if (next.query != nullptr) {
      // Polled with a sleep, which Windows rounds up to its timer tick, so
      // this path reports late by up to 16 ms.
      for (;;) {
        BOOL done = FALSE;
        HRESULT result =
            d->context->GetData(next.query.Get(), &done, sizeof(done), 0);
        if (FAILED(result)) {
          status = 1;
          break;
        }
        if (result == S_OK && done)
          break;
        Sleep(1);
      }
    }
    if (next.readback != nullptr) {
      next.readback(next.token, next.bytes, next.length, 0);
    } else {
      next.completion(next.token, status);
    }

    lock.lock();
  }
}

Device* AsDevice(void* device) {
  return static_cast<Device*>(device);
}

// Indexed by scene_core's PixelFormat.
DXGI_FORMAT FormatOf(uint32_t format) {
  static const DXGI_FORMAT kFormats[] = {
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_A8_UNORM,
      DXGI_FORMAT_R8_UNORM,
      DXGI_FORMAT_R8G8_UNORM,
      DXGI_FORMAT_R8G8B8A8_UNORM,
      DXGI_FORMAT_R8G8B8A8_UNORM_SRGB,
      DXGI_FORMAT_B8G8R8A8_UNORM,
      DXGI_FORMAT_B8G8R8A8_UNORM_SRGB,
      DXGI_FORMAT_R32G32B32A32_FLOAT,
      DXGI_FORMAT_R16G16B16A16_FLOAT,
      DXGI_FORMAT_R32_FLOAT,
      // TODO(native-d3d11-xr): the extended range formats have no exact
      // twin. Map them to a wide float format where a target asks for one.
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      // Direct3D 11 has no stencil-only format.
      DXGI_FORMAT_D24_UNORM_S8_UINT,
      DXGI_FORMAT_D24_UNORM_S8_UINT,
      DXGI_FORMAT_D32_FLOAT_S8X24_UINT,
      DXGI_FORMAT_BC1_UNORM,
      DXGI_FORMAT_BC1_UNORM_SRGB,
      DXGI_FORMAT_BC3_UNORM,
      DXGI_FORMAT_BC3_UNORM_SRGB,
      DXGI_FORMAT_BC5_UNORM,
      DXGI_FORMAT_BC7_UNORM,
      DXGI_FORMAT_BC7_UNORM_SRGB,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_UNKNOWN,
      DXGI_FORMAT_R16_FLOAT,
      DXGI_FORMAT_R16G16_FLOAT,
      DXGI_FORMAT_R16_UNORM,
      DXGI_FORMAT_R16_SNORM,
      DXGI_FORMAT_R16G16_UNORM,
      DXGI_FORMAT_R16G16_SNORM,
      DXGI_FORMAT_R16G16B16A16_UNORM,
  };
  if (format >= sizeof(kFormats) / sizeof(kFormats[0])) {
    return DXGI_FORMAT_UNKNOWN;
  }
  return kFormats[format];
}

// Bytes per texel of an uncompressed color format, or 0.
uint32_t BytesPerTexel(DXGI_FORMAT format) {
  switch (format) {
    case DXGI_FORMAT_A8_UNORM:
    case DXGI_FORMAT_R8_UNORM:
      return 1;
    case DXGI_FORMAT_R8G8_UNORM:
    case DXGI_FORMAT_R16_FLOAT:
    case DXGI_FORMAT_R16_UNORM:
    case DXGI_FORMAT_R16_SNORM:
      return 2;
    case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_R32_FLOAT:
    case DXGI_FORMAT_R16G16_FLOAT:
    case DXGI_FORMAT_R16G16_UNORM:
    case DXGI_FORMAT_R16G16_SNORM:
      return 4;
    case DXGI_FORMAT_R16G16B16A16_FLOAT:
    case DXGI_FORMAT_R16G16B16A16_UNORM:
      return 8;
    case DXGI_FORMAT_R32G32B32A32_FLOAT:
      return 16;
    default:
      return 0;
  }
}

D3D11_COMPARISON_FUNC CompareOf(uint32_t value) {
  static const D3D11_COMPARISON_FUNC kCompare[] = {
      D3D11_COMPARISON_NEVER,      D3D11_COMPARISON_ALWAYS,
      D3D11_COMPARISON_LESS,       D3D11_COMPARISON_EQUAL,
      D3D11_COMPARISON_LESS_EQUAL, D3D11_COMPARISON_GREATER,
      D3D11_COMPARISON_NOT_EQUAL,  D3D11_COMPARISON_GREATER_EQUAL,
  };
  return value < 8 ? kCompare[value] : D3D11_COMPARISON_ALWAYS;
}

D3D11_STENCIL_OP StencilOpOf(uint32_t value) {
  static const D3D11_STENCIL_OP kOps[] = {
      D3D11_STENCIL_OP_KEEP,     D3D11_STENCIL_OP_ZERO,
      D3D11_STENCIL_OP_REPLACE,  D3D11_STENCIL_OP_INCR_SAT,
      D3D11_STENCIL_OP_DECR_SAT, D3D11_STENCIL_OP_INVERT,
      D3D11_STENCIL_OP_INCR,     D3D11_STENCIL_OP_DECR,
  };
  return value < 8 ? kOps[value] : D3D11_STENCIL_OP_KEEP;
}

// [alpha] picks the alpha twin of a color factor, which is all the alpha
// slots of a blend state accept.
D3D11_BLEND BlendOf(uint32_t value, bool alpha) {
  switch (value) {
    case 0:
      return D3D11_BLEND_ZERO;
    case 1:
      return D3D11_BLEND_ONE;
    case 2:
      return alpha ? D3D11_BLEND_SRC_ALPHA : D3D11_BLEND_SRC_COLOR;
    case 3:
      return alpha ? D3D11_BLEND_INV_SRC_ALPHA : D3D11_BLEND_INV_SRC_COLOR;
    case 4:
      return D3D11_BLEND_SRC_ALPHA;
    case 5:
      return D3D11_BLEND_INV_SRC_ALPHA;
    case 6:
      return alpha ? D3D11_BLEND_DEST_ALPHA : D3D11_BLEND_DEST_COLOR;
    case 7:
      return alpha ? D3D11_BLEND_INV_DEST_ALPHA : D3D11_BLEND_INV_DEST_COLOR;
    case 8:
      return D3D11_BLEND_DEST_ALPHA;
    case 9:
      return D3D11_BLEND_INV_DEST_ALPHA;
    case 10:
      return alpha ? D3D11_BLEND_ONE : D3D11_BLEND_SRC_ALPHA_SAT;
    // TODO(native-blend-constant): the interface has no blend constant yet,
    // and Direct3D has one factor for color and alpha alike.
    case 11:
    case 13:
      return D3D11_BLEND_BLEND_FACTOR;
    case 12:
    case 14:
      return D3D11_BLEND_INV_BLEND_FACTOR;
    default:
      return D3D11_BLEND_ONE;
  }
}

D3D11_BLEND_OP BlendOpOf(uint32_t value) {
  switch (value) {
    case 1:
      return D3D11_BLEND_OP_SUBTRACT;
    case 2:
      return D3D11_BLEND_OP_REV_SUBTRACT;
    default:
      return D3D11_BLEND_OP_ADD;
  }
}

D3D11_PRIMITIVE_TOPOLOGY TopologyOf(uint32_t primitive) {
  static const D3D11_PRIMITIVE_TOPOLOGY kTopologies[] = {
      D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
      D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP,
      D3D11_PRIMITIVE_TOPOLOGY_LINELIST,
      D3D11_PRIMITIVE_TOPOLOGY_LINESTRIP,
      D3D11_PRIMITIVE_TOPOLOGY_POINTLIST,
  };
  return primitive < 5 ? kTopologies[primitive]
                       : D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
}

DXGI_FORMAT VertexFormatOf(uint32_t value) {
  static const DXGI_FORMAT kFormats[] = {
      DXGI_FORMAT_R32_FLOAT,       DXGI_FORMAT_R32G32_FLOAT,
      DXGI_FORMAT_R32G32B32_FLOAT, DXGI_FORMAT_R32G32B32A32_FLOAT,
      DXGI_FORMAT_R32_UINT,        DXGI_FORMAT_R32G32_UINT,
      DXGI_FORMAT_R32G32B32_UINT,  DXGI_FORMAT_R32G32B32A32_UINT,
      DXGI_FORMAT_R32_SINT,        DXGI_FORMAT_R32G32_SINT,
      DXGI_FORMAT_R32G32B32_SINT,  DXGI_FORMAT_R32G32B32A32_SINT,
  };
  return value < 12 ? kFormats[value] : DXGI_FORMAT_UNKNOWN;
}

D3D11_TEXTURE_ADDRESS_MODE AddressModeOf(uint32_t value) {
  switch (value) {
    case 1:
      return D3D11_TEXTURE_ADDRESS_WRAP;
    case 2:
      return D3D11_TEXTURE_ADDRESS_MIRROR;
    default:
      return D3D11_TEXTURE_ADDRESS_CLAMP;
  }
}

uint32_t MipSize(uint32_t base, uint32_t mip) {
  uint32_t size = base >> mip;
  return size < 1 ? 1 : size;
}

uint32_t Subresource(const Texture* texture, uint32_t mip, uint32_t slice) {
  // A volume has one subresource a mip, and its slices are not layers.
  return texture->type == 5 ? mip : mip + slice * texture->mips;
}

uint64_t Wide(const uint32_t* w) {
  return static_cast<uint64_t>(w[0]) | (static_cast<uint64_t>(w[1]) << 32);
}

float Float(uint32_t word) {
  float value;
  std::memcpy(&value, &word, sizeof(value));
  return value;
}

uint64_t Hash(const uint8_t* bytes, size_t length, uint64_t seed) {
  uint64_t hash = seed;
  for (size_t i = 0; i < length; i++) {
    hash = (hash ^ bytes[i]) * 1099511628211ull;
  }
  return hash;
}

constexpr uint64_t kHashSeed = 14695981039346656037ull;

// Where compiled shaders are kept between runs.
std::wstring CacheDirectory() {
  wchar_t named[MAX_PATH];
  DWORD length =
      GetEnvironmentVariableW(L"SCENE_NATIVE_SHADER_CACHE", named, MAX_PATH);
  std::wstring directory;
  if (length > 0 && length < MAX_PATH) {
    directory = named;
  } else {
    wchar_t local[MAX_PATH];
    length = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    if (length == 0 || length >= MAX_PATH)
      return L"";
    directory = std::wstring(local) + L"\\scene_native";
    CreateDirectoryW(directory.c_str(), nullptr);
    directory += L"\\shader_cache";
  }
  CreateDirectoryW(directory.c_str(), nullptr);
  return directory;
}

std::wstring CachePath(const Device* d, uint64_t hash) {
  if (d->cache.empty())
    return L"";
  wchar_t name[64];
  swprintf(name, 64, L"\\%016llx.dxbc",
           static_cast<unsigned long long>(hash ^ kCacheVersion));
  return d->cache + name;
}

void Put(std::vector<uint8_t>* out, uint32_t value) {
  const uint8_t* bytes = reinterpret_cast<const uint8_t*>(&value);
  out->insert(out->end(), bytes, bytes + 4);
}

void PutMap(std::vector<uint8_t>* out,
            const std::map<uint32_t, uint32_t>& map) {
  Put(out, static_cast<uint32_t>(map.size()));
  for (const auto& entry : map) {
    Put(out, entry.first);
    Put(out, entry.second);
  }
}

// What the cache keeps of one compiled shader.
struct Compiled {
  std::map<uint32_t, uint32_t> constant_registers;
  std::map<uint32_t, uint32_t> texture_registers;
  std::vector<std::string> outputs;
  std::vector<uint8_t> bytecode;
};

// Returns false for a file that is missing, cut short or from another
// version.
bool ReadCached(const std::wstring& path, Compiled* compiled) {
  if (path.empty())
    return false;
  FILE* file = _wfopen(path.c_str(), L"rb");
  if (file == nullptr)
    return false;
  std::vector<uint8_t> bytes;
  uint8_t chunk[65536];
  size_t read;
  while ((read = std::fread(chunk, 1, sizeof(chunk), file)) > 0) {
    bytes.insert(bytes.end(), chunk, chunk + read);
  }
  std::fclose(file);
  size_t at = 0;
  auto take = [&](uint32_t* value) {
    if (at + 4 > bytes.size())
      return false;
    std::memcpy(value, bytes.data() + at, 4);
    at += 4;
    return true;
  };
  auto take_map = [&](std::map<uint32_t, uint32_t>* map) {
    uint32_t count;
    if (!take(&count) || count > kMaxBindings)
      return false;
    for (uint32_t i = 0; i < count; i++) {
      uint32_t key, value;
      if (!take(&key) || !take(&value))
        return false;
      (*map)[key] = value;
    }
    return true;
  };
  uint32_t version, count, size;
  if (!take(&version) || version != kCacheVersion ||
      !take_map(&compiled->constant_registers) ||
      !take_map(&compiled->texture_registers) || !take(&count) || count > 64) {
    return false;
  }
  for (uint32_t i = 0; i < count; i++) {
    if (!take(&size) || at + size > bytes.size())
      return false;
    compiled->outputs.emplace_back(
        reinterpret_cast<const char*>(bytes.data() + at), size);
    at += size;
  }
  if (!take(&size) || at + size != bytes.size())
    return false;
  compiled->bytecode.assign(bytes.begin() + at, bytes.end());
  return true;
}

void WriteCached(const std::wstring& path, const Compiled& compiled) {
  if (path.empty())
    return;
  std::vector<uint8_t> bytes;
  Put(&bytes, kCacheVersion);
  PutMap(&bytes, compiled.constant_registers);
  PutMap(&bytes, compiled.texture_registers);
  Put(&bytes, static_cast<uint32_t>(compiled.outputs.size()));
  for (const std::string& output : compiled.outputs) {
    Put(&bytes, static_cast<uint32_t>(output.size()));
    bytes.insert(bytes.end(), output.begin(), output.end());
  }
  Put(&bytes, static_cast<uint32_t>(compiled.bytecode.size()));
  bytes.insert(bytes.end(), compiled.bytecode.begin(), compiled.bytecode.end());
  // Written beside its name and renamed, so a reader never sees half a file.
  std::wstring partial = path + L".part";
  FILE* file = _wfopen(partial.c_str(), L"wb");
  if (file == nullptr)
    return;
  std::fwrite(bytes.data(), 1, bytes.size(), file);
  std::fclose(file);
  MoveFileExW(partial.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING);
}

// The stage of a SPIR-V module's entry point, 0 for vertex and 4 for
// fragment, or -1.
int StageOf(const std::vector<uint32_t>& words) {
  for (size_t at = 5; at < words.size();) {
    uint32_t length = words[at] >> 16;
    if (length == 0)
      break;
    if ((words[at] & 0xFFFF) == 15 && at + 1 < words.size()) {
      return static_cast<int>(words[at + 1]);
    }
    at += length;
  }
  return -1;
}

// Translates a SPIR-V module to HLSL, handing out registers on the way.
// Returns a message on failure.
std::string Translate(const std::vector<uint32_t>& words,
                      Compiled* compiled,
                      std::string* hlsl) {
  try {
    spirv_cross::CompilerHLSL compiler(words);
    spirv_cross::CompilerHLSL::Options options;
    options.shader_model = 50;
    compiler.set_hlsl_options(options);
    spv::ExecutionModel model = compiler.get_execution_model();
    spirv_cross::ShaderResources resources = compiler.get_shader_resources();
    // Registers are handed out in binding order, which packs them into the
    // few slots a stage has.
    auto by_binding = [&](const spirv_cross::Resource& a,
                          const spirv_cross::Resource& b) {
      return compiler.get_decoration(a.id, spv::DecorationBinding) <
             compiler.get_decoration(b.id, spv::DecorationBinding);
    };
    std::vector<spirv_cross::Resource> blocks(resources.uniform_buffers.begin(),
                                              resources.uniform_buffers.end());
    std::sort(blocks.begin(), blocks.end(), by_binding);
    for (const spirv_cross::Resource& block : blocks) {
      spirv_cross::HLSLResourceBinding binding;
      binding.stage = model;
      binding.desc_set =
          compiler.get_decoration(block.id, spv::DecorationDescriptorSet);
      binding.binding =
          compiler.get_decoration(block.id, spv::DecorationBinding);
      binding.cbv.register_binding =
          static_cast<uint32_t>(compiled->constant_registers.size());
      compiler.add_hlsl_resource_binding(binding);
      compiled->constant_registers[binding.binding] =
          binding.cbv.register_binding;
    }
    std::vector<spirv_cross::Resource> images(resources.sampled_images.begin(),
                                              resources.sampled_images.end());
    std::sort(images.begin(), images.end(), by_binding);
    for (const spirv_cross::Resource& image : images) {
      spirv_cross::HLSLResourceBinding binding;
      binding.stage = model;
      binding.desc_set =
          compiler.get_decoration(image.id, spv::DecorationDescriptorSet);
      binding.binding =
          compiler.get_decoration(image.id, spv::DecorationBinding);
      // A texture and its sampler share a register number.
      binding.srv.register_binding =
          static_cast<uint32_t>(compiled->texture_registers.size());
      binding.sampler.register_binding = binding.srv.register_binding;
      compiler.add_hlsl_resource_binding(binding);
      compiled->texture_registers[binding.binding] =
          binding.srv.register_binding;
    }
    *hlsl = compiler.compile();
  } catch (const std::exception& error) {
    return std::string("SPIRV-Cross could not translate the shader. ") +
           error.what();
  }
  return "";
}

// Returns a message on failure.
std::string CompileHlsl(const std::string& hlsl,
                        bool fragment,
                        std::vector<uint8_t>* bytecode) {
  ComPtr<ID3DBlob> code;
  ComPtr<ID3DBlob> messages;
  // TODO(native-d3d11-shader-build): compile when the app is built and ship
  // the bytecode. The compiler takes seconds on a lit shader, so a first
  // run pays for it today.
  HRESULT result =
      D3DCompile(hlsl.data(), hlsl.size(), nullptr, nullptr, nullptr, "main",
                 fragment ? "ps_5_0" : "vs_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL1,
                 0, &code, &messages);
  if (FAILED(result)) {
    std::string text =
        messages ? std::string(
                       static_cast<const char*>(messages->GetBufferPointer()),
                       messages->GetBufferSize())
                 : "no message";
    return "The HLSL compiler refused the shader. " + text;
  }
  const uint8_t* bytes = static_cast<const uint8_t*>(code->GetBufferPointer());
  bytecode->assign(bytes, bytes + code->GetBufferSize());
  return "";
}

// Where the members of the translator's struct [name] start and end in
// [hlsl], or false when it declares none.
bool MemberRange(const std::string& hlsl,
                 const char* name,
                 size_t* begin,
                 size_t* end) {
  std::string opening = std::string("struct ") + name + "\n{\n";
  size_t at = hlsl.find(opening);
  if (at == std::string::npos)
    return false;
  *begin = at + opening.size();
  *end = hlsl.find("};", *begin);
  return *end != std::string::npos;
}

// The members of the translator's struct [name], one declaration each.
std::vector<std::string> Members(const std::string& hlsl, const char* name) {
  std::vector<std::string> members;
  size_t begin, end;
  if (!MemberRange(hlsl, name, &begin, &end))
    return members;
  while (begin < end) {
    size_t line = hlsl.find('\n', begin);
    if (line == std::string::npos || line > end)
      line = end;
    size_t first = hlsl.find_first_not_of(" \t", begin);
    if (first < line)
      members.push_back(hlsl.substr(first, line - first));
    begin = line + 1;
  }
  return members;
}

// The semantic of a member such as `float3 _12 : TEXCOORD0;`.
std::string SemanticOf(const std::string& member) {
  size_t colon = member.rfind(':');
  if (colon == std::string::npos)
    return "";
  size_t first = member.find_first_not_of(' ', colon + 1);
  size_t last = member.find(';', colon);
  if (first == std::string::npos || last == std::string::npos)
    return "";
  return member.substr(first, last - first);
}

// Rewrites a fragment shader's inputs to be [outputs] in order, so each
// lands in the register the vertex shader wrote it to. An output the
// shader does not read is declared under a name nothing uses, and inputs
// the rasterizer supplies follow.
std::string LinkInputs(const std::string& hlsl,
                       const std::vector<std::string>& outputs) {
  size_t begin, end;
  if (!MemberRange(hlsl, "SPIRV_Cross_Input", &begin, &end))
    return hlsl;
  std::vector<std::string> inputs = Members(hlsl, "SPIRV_Cross_Input");
  std::vector<bool> placed(inputs.size(), false);
  std::string members;
  for (size_t i = 0; i < outputs.size(); i++) {
    std::string semantic = SemanticOf(outputs[i]);
    bool read = false;
    for (size_t j = 0; j < inputs.size() && !read; j++) {
      if (placed[j] || SemanticOf(inputs[j]) != semantic)
        continue;
      members += "    " + inputs[j] + "\n";
      placed[j] = true;
      read = true;
    }
    if (read)
      continue;
    // The declaration is the type, the name, then the semantic.
    size_t colon = outputs[i].rfind(':');
    size_t name_end = outputs[i].find_last_not_of(' ', colon - 1);
    size_t name_begin = outputs[i].find_last_of(' ', name_end);
    if (colon == std::string::npos || name_begin == std::string::npos)
      continue;
    members += "    " + outputs[i].substr(0, name_begin + 1) + "sn_unread_" +
               std::to_string(i) + " " + outputs[i].substr(colon) + "\n";
  }
  for (size_t j = 0; j < inputs.size(); j++) {
    if (!placed[j])
      members += "    " + inputs[j] + "\n";
  }
  return hlsl.substr(0, begin) + members + hlsl.substr(end);
}

// The pixel shader [fragment] becomes beside [vertex], compiled on first
// use. Returns null with a message in [failure].
ID3D11PixelShader* Link(Device* d,
                        Shader* fragment,
                        const Shader* vertex,
                        std::string* failure) {
  std::string key;
  for (const std::string& output : vertex->outputs)
    key += output + "\n";
  auto found = fragment->linked.find(key);
  if (found != fragment->linked.end())
    return found->second.Get();

  Compiled compiled;
  std::wstring cached =
      CachePath(d, Hash(reinterpret_cast<const uint8_t*>(key.data()),
                        key.size(), fragment->hash));
  if (!ReadCached(cached, &compiled)) {
    compiled = Compiled();
    if (fragment->hlsl.empty()) {
      *failure = Translate(fragment->spirv, &compiled, &fragment->hlsl);
      if (!failure->empty())
        return nullptr;
    } else {
      compiled.constant_registers = fragment->constant_registers;
      compiled.texture_registers = fragment->texture_registers;
    }
    *failure = CompileHlsl(LinkInputs(fragment->hlsl, vertex->outputs), true,
                           &compiled.bytecode);
    if (!failure->empty())
      return nullptr;
    WriteCached(cached, compiled);
  }
  fragment->constant_registers = compiled.constant_registers;
  fragment->texture_registers = compiled.texture_registers;
  ComPtr<ID3D11PixelShader> shader;
  if (FAILED(d->device->CreatePixelShader(compiled.bytecode.data(),
                                          compiled.bytecode.size(), nullptr,
                                          &shader))) {
    *failure = "Direct3D refused the compiled fragment shader.";
    return nullptr;
  }
  fragment->linked[key] = shader;
  return shader.Get();
}

// The Direct3D object a buffer is bound through as geometry or as constants,
// made the first time it is bound that way.
ID3D11Buffer* Bound(Device* d, Buffer* buffer, bool constants) {
  ComPtr<ID3D11Buffer>& object =
      constants ? buffer->constants : buffer->geometry;
  if (object != nullptr)
    return object.Get();
  D3D11_BUFFER_DESC desc = {};
  desc.ByteWidth = buffer->padded;
  desc.Usage = D3D11_USAGE_DEFAULT;
  desc.BindFlags = constants
                       ? D3D11_BIND_CONSTANT_BUFFER
                       : (D3D11_BIND_VERTEX_BUFFER | D3D11_BIND_INDEX_BUFFER);
  D3D11_SUBRESOURCE_DATA data = {};
  data.pSysMem = buffer->shadow;
  d->device->CreateBuffer(&desc, &data, &object);
  return object.Get();
}

ID3D11RenderTargetView* ColorView(Device* d,
                                  Texture* texture,
                                  uint32_t mip,
                                  uint32_t slice) {
  uint64_t key = (static_cast<uint64_t>(mip) << 32) | slice;
  auto found = texture->color_views.find(key);
  if (found != texture->color_views.end())
    return found->second.Get();
  D3D11_RENDER_TARGET_VIEW_DESC desc = {};
  desc.Format = texture->format;
  if (texture->type == 5) {
    desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE3D;
    desc.Texture3D.MipSlice = mip;
    desc.Texture3D.FirstWSlice = slice;
    desc.Texture3D.WSize = 1;
  } else if (texture->samples > 1) {
    desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DMS;
  } else if (texture->layers > 1) {
    desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2DARRAY;
    desc.Texture2DArray.MipSlice = mip;
    desc.Texture2DArray.FirstArraySlice = slice;
    desc.Texture2DArray.ArraySize = 1;
  } else {
    desc.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D;
    desc.Texture2D.MipSlice = mip;
  }
  ComPtr<ID3D11RenderTargetView> view;
  d->device->CreateRenderTargetView(texture->resource.Get(), &desc, &view);
  texture->color_views[key] = view;
  return view.Get();
}

ID3D11DepthStencilView* DepthView(Device* d,
                                  Texture* texture,
                                  uint32_t mip,
                                  uint32_t slice) {
  uint64_t key = (static_cast<uint64_t>(mip) << 32) | slice;
  auto found = texture->depth_views.find(key);
  if (found != texture->depth_views.end())
    return found->second.Get();
  D3D11_DEPTH_STENCIL_VIEW_DESC desc = {};
  desc.Format = texture->target_format;
  if (texture->samples > 1) {
    desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DMS;
  } else if (texture->layers > 1) {
    desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DARRAY;
    desc.Texture2DArray.MipSlice = mip;
    desc.Texture2DArray.FirstArraySlice = slice;
    desc.Texture2DArray.ArraySize = 1;
  } else {
    desc.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2D;
    desc.Texture2D.MipSlice = mip;
  }
  ComPtr<ID3D11DepthStencilView> view;
  d->device->CreateDepthStencilView(texture->resource.Get(), &desc, &view);
  texture->depth_views[key] = view;
  return view.Get();
}

ID3D11SamplerState* SamplerFor(Device* d, uint32_t key) {
  auto found = d->samplers.find(key);
  if (found != d->samplers.end())
    return found->second.Get();
  D3D11_SAMPLER_DESC desc = {};
  uint32_t anisotropy = (key >> 8) & 0xFF;
  if (anisotropy > 1) {
    desc.Filter = D3D11_FILTER_ANISOTROPIC;
    desc.MaxAnisotropy = anisotropy > 16 ? 16 : anisotropy;
  } else {
    // Bits of D3D11_FILTER for linear filtering of each stage.
    uint32_t filter = 0;
    if (key & 1)
      filter |= 0x10;
    if (key & 2)
      filter |= 0x4;
    if (key & 4)
      filter |= 0x1;
    desc.Filter = static_cast<D3D11_FILTER>(filter);
    desc.MaxAnisotropy = 1;
  }
  desc.AddressU = AddressModeOf((key >> 4) & 3);
  desc.AddressV = AddressModeOf((key >> 6) & 3);
  // The interface has no depth address mode, so volumes follow the height.
  desc.AddressW = desc.AddressV;
  desc.ComparisonFunc = D3D11_COMPARISON_NEVER;
  // A texture with one mip is sampled at its base level only.
  desc.MaxLOD = (key & 8) ? FLT_MAX : 0.0f;
  ComPtr<ID3D11SamplerState> state;
  d->device->CreateSamplerState(&desc, &state);
  d->samplers[key] = state;
  return state.Get();
}

// What one stream's render pass has bound. Direct3D's slots depend on the
// pipeline, which is bound after its resources, so binds are kept here and
// applied at a draw.
struct PassState {
  std::shared_ptr<Pipeline> pipeline;
  bool open = false;
  bool has_depth = false;
  bool multisampled = false;
  bool bindings_dirty = true;
  bool raster_dirty = true;
  uint32_t cull = 0;
  uint32_t winding = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  struct Uniform {
    std::shared_ptr<Buffer> buffer;
    uint64_t offset = 0;
    uint32_t length = 0;
  };
  struct Sampled {
    std::shared_ptr<Texture> texture;
    uint32_t sampler = 0;
  };
  struct Stream {
    std::shared_ptr<Buffer> buffer;
    uint64_t offset = 0;
  };
  Uniform uniforms[2][kMaxBindings];
  Sampled textures[2][kMaxBindings];
  Stream streams[kMaxStreams];
  // Multisampled attachments to resolve when the pass ends.
  struct Resolve {
    std::shared_ptr<Texture> from;
    std::shared_ptr<Texture> to;
  };
  std::vector<Resolve> resolves;
};

void EndRenderPass(Device* d, PassState* pass) {
  if (!pass->open)
    return;
  for (const PassState::Resolve& resolve : pass->resolves) {
    d->context->ResolveSubresource(resolve.to->resource.Get(), 0,
                                   resolve.from->resource.Get(), 0,
                                   resolve.to->format);
  }
  // Nothing stays bound, so a texture drawn into here can be sampled next.
  d->context->OMSetRenderTargets(0, nullptr, nullptr);
  ID3D11ShaderResourceView* none[16] = {};
  d->context->VSSetShaderResources(0, 16, none);
  d->context->PSSetShaderResources(0, 16, none);
  pass->resolves.clear();
  pass->open = false;
}

std::string BeginRenderPass(Device* d, const uint32_t* w, PassState* pass) {
  *pass = PassState();
  ID3D11RenderTargetView* colors[8] = {};
  uint32_t color_count = *w++;
  if (color_count > 8)
    return "A render pass has too many color attachments.";
  for (uint32_t i = 0; i < color_count; i++) {
    std::shared_ptr<Texture> texture = d->textures.Get(w[0]);
    if (texture == nullptr)
      return "A color attachment was released.";
    pass->width = MipSize(texture->width, w[1]);
    pass->height = MipSize(texture->height, w[1]);
    pass->multisampled = texture->samples > 1;
    colors[i] = ColorView(d, texture.get(), w[1], w[2]);
    if (colors[i] == nullptr)
      return "A color attachment has no target view.";
    if (w[3] == 2) {
      const float clear[4] = {Float(w[5]), Float(w[6]), Float(w[7]),
                              Float(w[8])};
      d->context->ClearRenderTargetView(colors[i], clear);
    }
    if (w[9] != 0) {
      std::shared_ptr<Texture> resolve = d->textures.Get(w[9]);
      if (resolve == nullptr)
        return "A resolve attachment was released.";
      pass->resolves.push_back({texture, resolve});
    }
    w += 10;
  }
  ID3D11DepthStencilView* depth = nullptr;
  if (w[0] != 0) {
    std::shared_ptr<Texture> texture = d->textures.Get(w[0]);
    if (texture == nullptr)
      return "The depth attachment was released.";
    pass->width = MipSize(texture->width, w[1]);
    pass->height = MipSize(texture->height, w[1]);
    pass->multisampled = texture->samples > 1;
    depth = DepthView(d, texture.get(), w[1], w[2]);
    if (depth == nullptr)
      return "The depth attachment has no target view.";
    UINT flags = 0;
    if (w[3] == 2)
      flags |= D3D11_CLEAR_DEPTH;
    if (w[6] == 2)
      flags |= D3D11_CLEAR_STENCIL;
    if (flags != 0) {
      d->context->ClearDepthStencilView(depth, flags, Float(w[5]),
                                        static_cast<UINT8>(w[8]));
    }
    pass->has_depth = true;
  }
  d->context->OMSetRenderTargets(color_count, colors, depth);
  // Every pass starts from the same state, whatever the last one set.
  D3D11_VIEWPORT viewport = {
      0, 0, static_cast<float>(pass->width), static_cast<float>(pass->height),
      0, 1};
  d->context->RSSetViewports(1, &viewport);
  D3D11_RECT scissor = {0, 0, static_cast<LONG>(pass->width),
                        static_cast<LONG>(pass->height)};
  d->context->RSSetScissorRects(1, &scissor);
  pass->open = true;
  return "";
}

void ApplyRasterState(Device* d, PassState* pass) {
  if (!pass->raster_dirty)
    return;
  uint32_t fill = pass->pipeline ? pass->pipeline->polygon_mode : 0;
  uint32_t key = pass->cull | (pass->winding << 2) | (fill << 3) |
                 ((pass->multisampled ? 1u : 0u) << 4);
  ComPtr<ID3D11RasterizerState>& state = d->raster_states[key];
  if (state == nullptr) {
    D3D11_RASTERIZER_DESC desc = {};
    desc.FillMode = fill == 1 ? D3D11_FILL_WIREFRAME : D3D11_FILL_SOLID;
    desc.CullMode = pass->cull == 1   ? D3D11_CULL_FRONT
                    : pass->cull == 2 ? D3D11_CULL_BACK
                                      : D3D11_CULL_NONE;
    desc.FrontCounterClockwise = pass->winding == 1;
    desc.DepthClipEnable = TRUE;
    desc.ScissorEnable = TRUE;
    desc.MultisampleEnable = pass->multisampled;
    d->device->CreateRasterizerState(&desc, &state);
  }
  d->context->RSSetState(state.Get());
  pass->raster_dirty = false;
}

// Binds whatever the pipeline reads to the registers its shaders were
// compiled with.
std::string ApplyBindings(Device* d, PassState* pass) {
  Pipeline* pipeline = pass->pipeline.get();
  if (pipeline == nullptr)
    return "A draw has no pipeline.";
  if (!pass->bindings_dirty)
    return "";
  for (uint32_t slot = 0; slot < kMaxStreams; slot++) {
    const PassState::Stream& stream = pass->streams[slot];
    if (stream.buffer == nullptr || pipeline->strides[slot] == 0)
      continue;
    ID3D11Buffer* buffer = Bound(d, stream.buffer.get(), false);
    UINT stride = pipeline->strides[slot];
    UINT offset = static_cast<UINT>(stream.offset);
    d->context->IASetVertexBuffers(slot, 1, &buffer, &stride, &offset);
  }
  for (const Binding& binding : pipeline->bindings) {
    bool fragment = binding.stage == SN_STAGE_FRAGMENT;
    Shader* shader =
        fragment ? pipeline->fragment.get() : pipeline->vertex.get();
    if (binding.texture) {
      auto found = shader->texture_registers.find(binding.index);
      // The compiler dropped a texture the shader never reads.
      if (found == shader->texture_registers.end())
        continue;
      const PassState::Sampled& sampled =
          pass->textures[binding.stage][binding.index];
      if (sampled.texture == nullptr || sampled.texture->sampled == nullptr) {
        return "A draw samples a texture nothing was bound to.";
      }
      ID3D11ShaderResourceView* view = sampled.texture->sampled.Get();
      ID3D11SamplerState* sampler = SamplerFor(d, sampled.sampler);
      if (fragment) {
        d->context->PSSetShaderResources(found->second, 1, &view);
        d->context->PSSetSamplers(found->second, 1, &sampler);
      } else {
        d->context->VSSetShaderResources(found->second, 1, &view);
        d->context->VSSetSamplers(found->second, 1, &sampler);
      }
      continue;
    }
    auto found = shader->constant_registers.find(binding.index);
    if (found == shader->constant_registers.end())
      continue;
    const PassState::Uniform& uniform =
        pass->uniforms[binding.stage][binding.index];
    if (uniform.buffer == nullptr) {
      return "A draw reads a uniform block nothing was bound to.";
    }
    if (uniform.offset % kConstantRange != 0) {
      return "A uniform block is bound at an offset that is not a multiple of "
             "256 bytes.";
    }
    ID3D11Buffer* buffer = Bound(d, uniform.buffer.get(), true);
    uint32_t size = binding.size != 0 ? binding.size : uniform.length;
    uint32_t range =
        ((size + kConstantRange - 1) / kConstantRange) * kConstantRange;
    uint64_t available = uniform.buffer->padded - uniform.offset;
    if (range > available)
      range = static_cast<uint32_t>(available);
    UINT first = static_cast<UINT>(uniform.offset / 16);
    UINT count = range / 16;
    if (fragment) {
      d->context->PSSetConstantBuffers1(found->second, 1, &buffer, &first,
                                        &count);
    } else {
      d->context->VSSetConstantBuffers1(found->second, 1, &buffer, &first,
                                        &count);
    }
  }
  pass->bindings_dirty = false;
  return "";
}

// words: depth compare, depth write, stencil enabled, then six words for
// the front face and six for the back.
void ApplyDepthState(Device* d, PassState* pass, const uint32_t* a, UINT ref) {
  std::vector<uint32_t> key(a, a + 15);
  key.push_back(pass->has_depth ? 1 : 0);
  ComPtr<ID3D11DepthStencilState>& state = d->depth_states[key];
  if (state == nullptr) {
    D3D11_DEPTH_STENCIL_DESC desc = {};
    bool write = a[1] != 0;
    D3D11_COMPARISON_FUNC compare = CompareOf(a[0]);
    // Direct3D writes depth only while the depth test is on.
    desc.DepthEnable =
        pass->has_depth && (write || compare != D3D11_COMPARISON_ALWAYS);
    desc.DepthWriteMask =
        write ? D3D11_DEPTH_WRITE_MASK_ALL : D3D11_DEPTH_WRITE_MASK_ZERO;
    desc.DepthFunc = compare;
    desc.StencilEnable = a[2] != 0;
    const uint32_t* front = a + 3;
    const uint32_t* back = a + 9;
    // TODO(native-d3d11-stencil-masks): Direct3D has one read and one write
    // mask for both faces, so the front face's are used.
    desc.StencilReadMask = static_cast<UINT8>(front[4]);
    desc.StencilWriteMask = static_cast<UINT8>(front[5]);
    desc.FrontFace = {StencilOpOf(front[1]), StencilOpOf(front[2]),
                      StencilOpOf(front[3]), CompareOf(front[0])};
    desc.BackFace = {StencilOpOf(back[1]), StencilOpOf(back[2]),
                     StencilOpOf(back[3]), CompareOf(back[0])};
    d->device->CreateDepthStencilState(&desc, &state);
  }
  d->context->OMSetDepthStencilState(state.Get(), ref);
}

constexpr UINT kWakeMessage = WM_APP + 1;
constexpr UINT kCloseMessage = WM_APP + 2;
constexpr UINT_PTR kModalTimer = 1;
const wchar_t kWindowClass[] = L"SceneNativeWindow";

void PushEvent(Window* w,
               uint32_t kind,
               uint32_t a,
               uint32_t b,
               uint32_t c,
               uint32_t d) {
  std::lock_guard<std::mutex> lock(w->mutex);
  // A caller that stopped polling does not grow the queue without bound.
  if (w->events.size() >= SN_EVENT_WORDS * 4096)
    return;
  const uint32_t words[SN_EVENT_WORDS] = {kind, a, b, c, d};
  w->events.insert(w->events.end(), words, words + SN_EVENT_WORDS);
}

// Calls the waiter back when the swap chain can take a frame or an event
// is queued.
void Service(Window* w) {
  sn_completion_fn waiter = nullptr;
  uint64_t token = 0;
  {
    std::lock_guard<std::mutex> lock(w->mutex);
    if (!w->frame_ready &&
        (w->frame_latency == nullptr ||
         WaitForSingleObject(w->frame_latency, 0) == WAIT_OBJECT_0)) {
      w->frame_ready = true;
    }
    if (w->waiter != nullptr && (w->frame_ready || !w->events.empty())) {
      waiter = w->waiter;
      token = w->waiter_token;
      w->waiter = nullptr;
    }
  }
  if (waiter != nullptr)
    waiter(token, 0);
}

LRESULT CALLBACK WindowProc(HWND hwnd,
                            UINT message,
                            WPARAM wparam,
                            LPARAM lparam) {
  if (message == WM_NCCREATE) {
    SetWindowLongPtrW(
        hwnd, GWLP_USERDATA,
        reinterpret_cast<LONG_PTR>(
            reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams));
  }
  Window* w = reinterpret_cast<Window*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (w == nullptr)
    return DefWindowProcW(hwnd, message, wparam, lparam);
  auto x = static_cast<uint32_t>(GET_X_LPARAM(lparam));
  auto y = static_cast<uint32_t>(GET_Y_LPARAM(lparam));
  switch (message) {
    case WM_SIZE:
      w->width = LOWORD(lparam);
      w->height = HIWORD(lparam);
      w->minimized = wparam == SIZE_MINIMIZED;
      PushEvent(w, SN_EVENT_RESIZE, LOWORD(lparam), HIWORD(lparam), w->dpi,
                wparam == SIZE_MINIMIZED);
      return 0;
    case WM_DPICHANGED: {
      // Windows names the rectangle that keeps the window its logical size.
      w->dpi = HIWORD(wparam);
      const RECT* to = reinterpret_cast<const RECT*>(lparam);
      SetWindowPos(hwnd, nullptr, to->left, to->top, to->right - to->left,
                   to->bottom - to->top, SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_CLOSE:
      // Closing is the caller's decision.
      PushEvent(w, SN_EVENT_CLOSE, 0, 0, 0, 0);
      return 0;
    case kCloseMessage:
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      PostQuitMessage(0);
      return 0;
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
      w->focused = message == WM_SETFOCUS;
      PushEvent(w, SN_EVENT_FOCUS, message == WM_SETFOCUS, 0, 0, 0);
      return 0;
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
    case WM_KEYUP:
    case WM_SYSKEYUP:
      PushEvent(w, SN_EVENT_KEY,
                message == WM_KEYDOWN || message == WM_SYSKEYDOWN,
                static_cast<uint32_t>(wparam), (lparam >> 16) & 0x1FF,
                // The bit is always set on the way up.
                (message == WM_KEYDOWN || message == WM_SYSKEYDOWN) &&
                    ((lparam >> 30) & 1));
      // System keys go on to Windows, which closes on Alt and F4.
      break;
    case WM_CHAR:
      PushEvent(w, SN_EVENT_TEXT, static_cast<uint32_t>(wparam), 0, 0, 0);
      return 0;
    case WM_MOUSEMOVE:
      PushEvent(w, SN_EVENT_POINTER_MOVE, x, y, 0, 0);
      return 0;
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN:
    case WM_MBUTTONDOWN:
      // A drag keeps reporting after the pointer leaves the window.
      SetCapture(hwnd);
      PushEvent(w, SN_EVENT_POINTER_BUTTON,
                message == WM_LBUTTONDOWN   ? 0
                : message == WM_RBUTTONDOWN ? 1
                                            : 2,
                1, x, y);
      return 0;
    case WM_LBUTTONUP:
    case WM_RBUTTONUP:
    case WM_MBUTTONUP:
      ReleaseCapture();
      PushEvent(w, SN_EVENT_POINTER_BUTTON,
                message == WM_LBUTTONUP   ? 0
                : message == WM_RBUTTONUP ? 1
                                          : 2,
                0, x, y);
      return 0;
    case WM_MOUSEWHEEL:
    case WM_MOUSEHWHEEL: {
      // The wheel reports its place on the screen, not in the window.
      POINT at = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      ScreenToClient(hwnd, &at);
      auto steps = static_cast<uint32_t>(GET_WHEEL_DELTA_WPARAM(wparam));
      bool sideways = message == WM_MOUSEHWHEEL;
      PushEvent(w, SN_EVENT_SCROLL, sideways ? steps : 0, sideways ? 0 : steps,
                static_cast<uint32_t>(at.x), static_cast<uint32_t>(at.y));
      return 0;
    }
    case WM_ENTERSIZEMOVE:
      // Windows runs its own loop while a window is dragged or sized, so a
      // timer keeps frames coming.
      SetTimer(hwnd, kModalTimer, USER_TIMER_MINIMUM, nullptr);
      return 0;
    case WM_EXITSIZEMOVE:
      KillTimer(hwnd, kModalTimer);
      return 0;
    case WM_TIMER:
      if (wparam == kModalTimer) {
        Service(w);
        return 0;
      }
      break;
    case WM_ERASEBKGND:
      return 1;
    default:
      break;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void RunWindow(Window* w,
               std::wstring title,
               uint32_t width,
               uint32_t height,
               std::promise<bool>* opened) {
  SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  WNDCLASSEXW window_class = {};
  window_class.cbSize = sizeof(window_class);
  window_class.lpfnWndProc = WindowProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  window_class.lpszClassName = kWindowClass;
  // A second window finds the class registered, which is fine.
  RegisterClassExW(&window_class);
  const DWORD style = WS_OVERLAPPEDWINDOW;
  HWND hwnd =
      CreateWindowExW(0, kWindowClass, title.c_str(), style, CW_USEDEFAULT,
                      CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, nullptr,
                      nullptr, window_class.hInstance, w);
  if (hwnd == nullptr) {
    opened->set_value(false);
    return;
  }
  // The size asked for is in logical pixels of the display it opened on.
  UINT dpi = GetDpiForWindow(hwnd);
  w->dpi = dpi;
  RECT frame = {0, 0, MulDiv(static_cast<int>(width), dpi, 96),
                MulDiv(static_cast<int>(height), dpi, 96)};
  AdjustWindowRectExForDpi(&frame, style, FALSE, 0, dpi);
  SetWindowPos(hwnd, nullptr, 0, 0, frame.right - frame.left,
               frame.bottom - frame.top,
               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
  w->hwnd = hwnd;
  ShowWindow(hwnd, SW_SHOWNORMAL);
  opened->set_value(true);

  for (;;) {
    Service(w);
    HANDLE latency = nullptr;
    {
      std::lock_guard<std::mutex> lock(w->mutex);
      if (w->waiter != nullptr && !w->frame_ready)
        latency = w->frame_latency;
    }
    DWORD woke = MsgWaitForMultipleObjectsEx(
        latency != nullptr ? 1 : 0, latency != nullptr ? &latency : nullptr,
        INFINITE, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    if (latency != nullptr && woke == WAIT_OBJECT_0) {
      std::lock_guard<std::mutex> lock(w->mutex);
      w->frame_ready = true;
      continue;
    }
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
      if (message.message == WM_QUIT)
        return;
      TranslateMessage(&message);
      DispatchMessageW(&message);
    }
  }
}

// Returns a message on failure.
std::string CreateSwapChain(Device* d, Window* w) {
  ComPtr<IDXGIDevice> dxgi;
  ComPtr<IDXGIAdapter> adapter;
  ComPtr<IDXGIFactory2> factory;
  if (FAILED(d->device.As(&dxgi)) || FAILED(dxgi->GetAdapter(&adapter)) ||
      FAILED(adapter->GetParent(IID_PPV_ARGS(&factory)))) {
    return "The device has no DXGI factory for a swap chain.";
  }
  DXGI_SWAP_CHAIN_DESC1 desc = {};
  desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  desc.BufferCount = 2;
  desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  desc.Scaling = DXGI_SCALING_STRETCH;
  desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
  HRESULT result = E_FAIL;
  for (UINT flags :
       {static_cast<UINT>(DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT),
        0u}) {
    desc.Flags = flags;
    result = factory->CreateSwapChainForHwnd(d->device.Get(), w->hwnd, &desc,
                                             nullptr, nullptr, &w->swap_chain);
    if (SUCCEEDED(result)) {
      w->swap_flags = flags;
      break;
    }
  }
  if (result == DXGI_ERROR_NOT_CURRENTLY_AVAILABLE) {
    return "Direct3D cannot present from a session with no desktop, such as "
           "a service or a remote shell.";
  }
  if (FAILED(result)) {
    char text[96];
    std::snprintf(text, sizeof(text),
                  "Direct3D could not make a swap chain for the window "
                  "(0x%08lX).",
                  static_cast<unsigned long>(result));
    return text;
  }
  // The window's keys are the app's, full screen on Alt and Enter included.
  factory->MakeWindowAssociation(w->hwnd, DXGI_MWA_NO_ALT_ENTER);
  DXGI_SWAP_CHAIN_DESC1 made = {};
  w->swap_chain->GetDesc1(&made);
  w->buffer_width = made.Width;
  w->buffer_height = made.Height;
  ComPtr<IDXGISwapChain2> paced;
  if (w->swap_flags != 0 && SUCCEEDED(w->swap_chain.As(&paced))) {
    // One frame in flight keeps input a frame from the display.
    paced->SetMaximumFrameLatency(1);
    std::lock_guard<std::mutex> lock(w->mutex);
    w->frame_latency = paced->GetFrameLatencyWaitableObject();
  }
  return "";
}

// Copies [texture] into the window's back buffer and shows it. Returns a
// message on failure.
std::string Present(Device* d, Window* w, Texture* texture) {
  uint32_t width = w->width;
  uint32_t height = w->height;
  // A minimized window has nothing to draw on.
  if (width == 0 || height == 0)
    return "";
  if (texture->format != DXGI_FORMAT_R8G8B8A8_UNORM || texture->samples != 1 ||
      texture->type == 5) {
    // TODO(native-d3d11-present-blit): draw the texture into the back
    // buffer, which would take any format and scale it.
    return "A window shows only a flat RGBA8 texture.";
  }
  if (width != w->buffer_width || height != w->buffer_height) {
    if (FAILED(w->swap_chain->ResizeBuffers(
            0, width, height, DXGI_FORMAT_UNKNOWN, w->swap_flags))) {
      return "The swap chain could not take the window's new size.";
    }
    w->buffer_width = width;
    w->buffer_height = height;
  }
  ComPtr<ID3D11Texture2D> back;
  if (FAILED(w->swap_chain->GetBuffer(0, IID_PPV_ARGS(&back)))) {
    return "The swap chain has no back buffer.";
  }
  if (texture->width != width || texture->height != height) {
    // A frame drawn for the size before a resize leaves an edge uncovered.
    ComPtr<ID3D11RenderTargetView> view;
    if (SUCCEEDED(
            d->device->CreateRenderTargetView(back.Get(), nullptr, &view))) {
      const float black[4] = {0, 0, 0, 1};
      d->context->ClearRenderTargetView(view.Get(), black);
    }
  }
  D3D11_BOX box = {0,
                   0,
                   0,
                   std::min(texture->width, width),
                   std::min(texture->height, height),
                   1};
  d->context->CopySubresourceRegion(back.Get(), 0, 0, 0, 0,
                                    texture->resource.Get(), 0, &box);
  {
    std::lock_guard<std::mutex> lock(w->mutex);
    w->frame_ready = false;
  }
  HRESULT result = w->swap_chain->Present(1, 0);
  if (result == DXGI_ERROR_DEVICE_REMOVED ||
      result == DXGI_ERROR_DEVICE_RESET) {
    return "The graphics device was lost while presenting.";
  }
  return "";
}

}  // namespace

extern "C" {

uint32_t sn_abi_version(void) {
  return SN_ABI_VERSION;
}

uint32_t sn_api(void) {
  return SN_API_D3D11;
}

void sn_free(void* memory) {
  std::free(memory);
}

void* sn_device_create(void) {
  auto d = std::make_unique<Device>();
  char forced[8];
  // The software rasterizer gives the same pixels on every machine.
  bool software = GetEnvironmentVariableA("SCENE_NATIVE_WARP", forced, 8) > 0 &&
                  forced[0] == '1';
  bool validate =
      GetEnvironmentVariableA("SCENE_NATIVE_VALIDATION", forced, 8) > 0 &&
      forced[0] == '1';
  const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1,
                                      D3D_FEATURE_LEVEL_11_0};
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  HRESULT result = E_FAIL;
  // The debug layer is an optional Windows feature, so it is tried first
  // and then done without.
  for (UINT flags : {validate ? D3D11_CREATE_DEVICE_DEBUG : 0u, 0u}) {
    for (D3D_DRIVER_TYPE type :
         {software ? D3D_DRIVER_TYPE_WARP : D3D_DRIVER_TYPE_HARDWARE,
          D3D_DRIVER_TYPE_WARP}) {
      result = D3D11CreateDevice(nullptr, type, nullptr, flags, levels, 2,
                                 D3D11_SDK_VERSION, &device, nullptr, &context);
      if (SUCCEEDED(result))
        break;
    }
    if (SUCCEEDED(result))
      break;
  }
  if (FAILED(result) || FAILED(context.As(&d->context)))
    return nullptr;
  // Uniform blocks are ranges of larger buffers, written a part at a time.
  D3D11_FEATURE_DATA_D3D11_OPTIONS options = {};
  if (FAILED(device->CheckFeatureSupport(D3D11_FEATURE_D3D11_OPTIONS, &options,
                                         sizeof(options))) ||
      !options.ConstantBufferOffsetting ||
      !options.ConstantBufferPartialUpdate) {
    std::fprintf(stderr,
                 "scene_native d3d11: the graphics driver cannot bind a range "
                 "of a constant buffer, which Direct3D 11.1 added.\n");
    return nullptr;
  }
  d->device = device;
  device.As(&d->dxgi);
  if (validate && FAILED(device.As(&d->messages))) {
    std::fprintf(stderr,
                 "scene_native d3d11: the debug layer is not installed, so "
                 "nothing is validated.\n");
  }
  // The reporter thread polls queries on the same context.
  ComPtr<ID3D10Multithread> threads;
  if (SUCCEEDED(context.As(&threads)))
    threads->SetMultithreadProtected(TRUE);
  ComPtr<IDXGIDevice> dxgi;
  ComPtr<IDXGIAdapter> adapter;
  DXGI_ADAPTER_DESC description = {};
  if (SUCCEEDED(device.As(&dxgi)) && SUCCEEDED(dxgi->GetAdapter(&adapter)) &&
      SUCCEEDED(adapter->GetDesc(&description))) {
    char name[256];
    WideCharToMultiByte(CP_UTF8, 0, description.Description, -1, name,
                        sizeof(name), nullptr, nullptr);
    d->name = name;
  }
  d->cache = CacheDirectory();
  Device* raw = d.release();
  raw->reporter = std::thread(RunReporter, raw);
  return raw;
}

void sn_device_destroy(void* device) {
  Device* d = AsDevice(device);
  {
    std::lock_guard<std::mutex> lock(d->mutex);
    d->closing = true;
  }
  d->wake.notify_one();
  d->reporter.join();
  delete d;
}

void sn_device_name(void* device, char* out, uint32_t capacity) {
  SetError(out, capacity, AsDevice(device)->name);
}

uint32_t sn_buffer_create(void* device, uint64_t size, void** contents) {
  Device* d = AsDevice(device);
  auto buffer = std::make_shared<Buffer>();
  buffer->size = size < 4 ? 4 : size;
  buffer->padded = static_cast<uint32_t>(
      ((buffer->size + kConstantRange - 1) / kConstantRange) * kConstantRange);
  buffer->shadow = static_cast<uint8_t*>(std::calloc(buffer->padded, 1));
  if (buffer->shadow == nullptr)
    return 0;
  if (contents != nullptr)
    *contents = buffer->shadow;
  return d->buffers.Add(std::move(buffer));
}

void sn_buffer_release(void* device, uint32_t handle) {
  AsDevice(device)->buffers.Remove(handle);
}

// TODO(native-d3d11-buffer-writes): write transient arenas through a
// dynamic buffer mapped without overwriting, which spares the driver a copy
// of each buffer still in use by the last frame.
void sn_buffer_sync(void* device, const uint32_t* words, uint64_t count) {
  Device* d = AsDevice(device);
  for (uint64_t i = 0; i + 2 < count; i += 3) {
    std::shared_ptr<Buffer> buffer = d->buffers.Get(words[i]);
    if (buffer == nullptr)
      continue;
    uint32_t offset = words[i + 1];
    uint32_t end = offset + words[i + 2];
    if (end > buffer->padded)
      end = buffer->padded;
    if (offset >= end)
      continue;
    D3D11_BOX box = {offset, 0, 0, end, 1, 1};
    if (buffer->geometry != nullptr) {
      d->context->UpdateSubresource(buffer->geometry.Get(), 0, &box,
                                    buffer->shadow + offset, 0, 0);
    }
    if (buffer->constants != nullptr) {
      // A constant buffer takes a partial write only through the 11.1
      // context, and only in whole ranges.
      box.left = (offset / kConstantRange) * kConstantRange;
      box.right =
          ((end + kConstantRange - 1) / kConstantRange) * kConstantRange;
      // Nothing still drawing reads these bytes, which is the same promise
      // a write to shared memory rests on with the other APIs.
      d->context->UpdateSubresource1(buffer->constants.Get(), 0, &box,
                                     buffer->shadow + box.left, 0, 0,
                                     D3D11_COPY_NO_OVERWRITE);
    }
  }
}

uint32_t sn_texture_create(void* device, const uint32_t* words) {
  Device* d = AsDevice(device);
  auto texture = std::make_shared<Texture>();
  texture->type = words[0];
  texture->format = FormatOf(words[1]);
  texture->width = words[2];
  texture->height = words[3];
  texture->mips = words[5] < 1 ? 1 : words[5];
  texture->samples = words[6] < 1 ? 1 : words[6];
  uint32_t usage = words[7];
  if (texture->format == DXGI_FORMAT_UNKNOWN || texture->type == 3)
    return 0;
  uint32_t depth_or_layers = words[4] < 1 ? 1 : words[4];
  texture->texel = BytesPerTexel(texture->format);
  DXGI_FORMAT resource_format = texture->format;
  texture->sample_format = texture->format;
  texture->target_format = texture->format;
  // Depth is sampled through a typeless resource.
  if (texture->format == DXGI_FORMAT_D24_UNORM_S8_UINT) {
    texture->is_depth = true;
    resource_format = DXGI_FORMAT_R24G8_TYPELESS;
    texture->sample_format = DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
  } else if (texture->format == DXGI_FORMAT_D32_FLOAT_S8X24_UINT) {
    texture->is_depth = true;
    resource_format = DXGI_FORMAT_R32G8X24_TYPELESS;
    texture->sample_format = DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
  }
  bool target = (usage & SN_USAGE_RENDER_TARGET) != 0;
  bool read = (usage & SN_USAGE_SHADER_READ) != 0;
  UINT bind = 0;
  if (read)
    bind |= D3D11_BIND_SHADER_RESOURCE;
  if (target) {
    bind |=
        texture->is_depth ? D3D11_BIND_DEPTH_STENCIL : D3D11_BIND_RENDER_TARGET;
  }

  D3D11_SHADER_RESOURCE_VIEW_DESC view = {};
  view.Format = texture->sample_format;
  HRESULT result;
  if (texture->type == 5) {
    texture->depth = depth_or_layers;
    D3D11_TEXTURE3D_DESC desc = {};
    desc.Width = texture->width;
    desc.Height = texture->height;
    desc.Depth = texture->depth;
    desc.MipLevels = texture->mips;
    desc.Format = resource_format;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = bind;
    ComPtr<ID3D11Texture3D> volume;
    result = d->device->CreateTexture3D(&desc, nullptr, &volume);
    texture->resource = volume;
    view.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE3D;
    view.Texture3D.MipLevels = texture->mips;
  } else {
    D3D11_TEXTURE2D_DESC desc = {};
    desc.Width = texture->width;
    desc.Height = texture->height;
    desc.MipLevels = texture->mips;
    desc.ArraySize = 1;
    desc.Format = resource_format;
    desc.SampleDesc.Count = texture->samples;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = bind;
    if (texture->type == 2) {
      desc.ArraySize = 6;
      desc.MiscFlags = D3D11_RESOURCE_MISC_TEXTURECUBE;
      view.ViewDimension = D3D11_SRV_DIMENSION_TEXTURECUBE;
      view.TextureCube.MipLevels = texture->mips;
    } else if (texture->type == 4) {
      desc.ArraySize = depth_or_layers;
      view.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DARRAY;
      view.Texture2DArray.MipLevels = texture->mips;
      view.Texture2DArray.ArraySize = depth_or_layers;
    } else if (texture->samples > 1) {
      view.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
    } else {
      view.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
      view.Texture2D.MipLevels = texture->mips;
    }
    texture->layers = desc.ArraySize;
    ComPtr<ID3D11Texture2D> flat;
    result = d->device->CreateTexture2D(&desc, nullptr, &flat);
    texture->resource = flat;
  }
  if (FAILED(result))
    return 0;
  if (read) {
    d->device->CreateShaderResourceView(texture->resource.Get(), &view,
                                        &texture->sampled);
  }
  return d->textures.Add(std::move(texture));
}

void sn_texture_release(void* device, uint32_t handle) {
  AsDevice(device)->textures.Remove(handle);
}

int32_t sn_texture_write(void* device,
                         uint32_t handle,
                         uint32_t mip,
                         uint32_t slice,
                         const uint8_t* bytes,
                         uint64_t length) {
  Device* d = AsDevice(device);
  std::shared_ptr<Texture> texture = d->textures.Get(handle);
  if (texture == nullptr)
    return 1;
  if (texture->texel == 0 || texture->samples != 1)
    return 3;
  uint32_t width = MipSize(texture->width, mip);
  uint32_t height = MipSize(texture->height, mip);
  uint32_t row = width * texture->texel;
  if (length < static_cast<uint64_t>(row) * height)
    return 4;
  if (texture->type == 5) {
    D3D11_BOX box = {0, 0, slice, width, height, slice + 1};
    d->context->UpdateSubresource(texture->resource.Get(), mip, &box, bytes,
                                  row, row * height);
  } else {
    d->context->UpdateSubresource(texture->resource.Get(),
                                  Subresource(texture.get(), mip, slice),
                                  nullptr, bytes, row, row * height);
  }
  return 0;
}

int32_t sn_texture_read(void* device,
                        uint32_t handle,
                        uint32_t mip,
                        uint32_t slice,
                        sn_readback_fn callback,
                        uint64_t token) {
  Device* d = AsDevice(device);
  std::shared_ptr<Texture> texture = d->textures.Get(handle);
  if (texture == nullptr)
    return 1;
  if (texture->texel == 0 || texture->samples != 1 || texture->type == 5) {
    return 3;
  }
  uint32_t width = MipSize(texture->width, mip);
  uint32_t height = MipSize(texture->height, mip);
  // TODO(native-d3d11-readback): keep staging textures, and map without
  // blocking the caller.
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = width;
  desc.Height = height;
  desc.MipLevels = 1;
  desc.ArraySize = 1;
  desc.Format = texture->format;
  desc.SampleDesc.Count = 1;
  desc.Usage = D3D11_USAGE_STAGING;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  ComPtr<ID3D11Texture2D> staging;
  if (FAILED(d->device->CreateTexture2D(&desc, nullptr, &staging)))
    return 5;
  d->context->CopySubresourceRegion(
      staging.Get(), 0, 0, 0, 0, texture->resource.Get(),
      Subresource(texture.get(), mip, slice), nullptr);
  D3D11_MAPPED_SUBRESOURCE mapped = {};
  if (FAILED(d->context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped))) {
    return 6;
  }
  uint32_t row = width * texture->texel;
  uint64_t size = static_cast<uint64_t>(row) * height;
  uint8_t* copy = static_cast<uint8_t*>(std::malloc(static_cast<size_t>(size)));
  // The rows Direct3D hands back may be padded, and the readback is not.
  for (uint32_t y = 0; y < height; y++) {
    std::memcpy(copy + static_cast<size_t>(y) * row,
                static_cast<const uint8_t*>(mapped.pData) +
                    static_cast<size_t>(y) * mapped.RowPitch,
                row);
  }
  d->context->Unmap(staging.Get(), 0);
  Pending pending;
  pending.readback = callback;
  pending.token = token;
  pending.bytes = copy;
  pending.length = size;
  Report(d, std::move(pending));
  return 0;
}

uint32_t sn_shader_create(void* device,
                          const uint8_t* source,
                          uint64_t length,
                          const char* entrypoint,
                          char* error,
                          uint32_t error_capacity) {
  (void)entrypoint;
  Device* d = AsDevice(device);
  if (length < 20 || (length & 3) != 0) {
    SetError(error, error_capacity, "The shader is not a SPIR-V module.");
    return 0;
  }
  auto shader = std::make_shared<Shader>();
  shader->hash = Hash(source, static_cast<size_t>(length), kHashSeed);
  std::vector<uint32_t> words(static_cast<size_t>(length / 4));
  std::memcpy(words.data(), source, static_cast<size_t>(length));
  int stage = StageOf(words);
  if (stage != 0 && stage != 4) {
    // TODO(native-d3d11-compute): compile compute shaders.
    SetError(error, error_capacity,
             "Only vertex and fragment shaders are supported.");
    return 0;
  }
  shader->fragment = stage == 4;
  if (shader->fragment) {
    // Compiled when a pipeline pairs it with a vertex shader.
    shader->spirv = std::move(words);
    char check[8];
    if (GetEnvironmentVariableA("SCENE_NATIVE_D3D11_CHECK", check, 8) > 0 &&
        check[0] == '1') {
      // Compiles the shader as it stands, which finds what the compiler
      // refuses without a vertex shader to pair it with.
      Compiled compiled;
      std::string failure = Translate(shader->spirv, &compiled, &shader->hlsl);
      if (failure.empty()) {
        shader->constant_registers = compiled.constant_registers;
        shader->texture_registers = compiled.texture_registers;
        failure = CompileHlsl(shader->hlsl, true, &compiled.bytecode);
      }
      if (!failure.empty()) {
        SetError(error, error_capacity, failure);
        return 0;
      }
    }
    return d->shaders.Add(std::move(shader));
  }

  Compiled compiled;
  std::wstring cached = CachePath(d, shader->hash);
  if (!ReadCached(cached, &compiled)) {
    compiled = Compiled();
    std::string hlsl;
    std::string failure = Translate(words, &compiled, &hlsl);
    if (failure.empty()) {
      compiled.outputs = Members(hlsl, "SPIRV_Cross_Output");
      failure = CompileHlsl(hlsl, false, &compiled.bytecode);
    }
    if (!failure.empty()) {
      SetError(error, error_capacity, failure);
      return 0;
    }
    WriteCached(cached, compiled);
  }
  shader->constant_registers = std::move(compiled.constant_registers);
  shader->texture_registers = std::move(compiled.texture_registers);
  shader->outputs = std::move(compiled.outputs);
  shader->bytecode = std::move(compiled.bytecode);
  if (FAILED(d->device->CreateVertexShader(shader->bytecode.data(),
                                           shader->bytecode.size(), nullptr,
                                           &shader->vertex_shader))) {
    SetError(error, error_capacity, "Direct3D refused the compiled shader.");
    return 0;
  }
  return d->shaders.Add(std::move(shader));
}

void sn_shader_release(void* device, uint32_t handle) {
  AsDevice(device)->shaders.Remove(handle);
}

uint32_t sn_render_pipeline_create(void* device,
                                   const uint32_t* words,
                                   char* error,
                                   uint32_t error_capacity) {
  Device* d = AsDevice(device);
  const uint32_t* w = words;
  auto pipeline = std::make_shared<Pipeline>();
  pipeline->vertex = d->shaders.Get(*w++);
  pipeline->fragment = d->shaders.Get(*w++);
  if (pipeline->vertex == nullptr || pipeline->fragment == nullptr) {
    SetError(error, error_capacity, "A pipeline shader was released.");
    return 0;
  }
  if (pipeline->vertex->fragment || !pipeline->fragment->fragment) {
    SetError(error, error_capacity,
             "A pipeline's shaders are in the wrong stages.");
    return 0;
  }
  std::string link_failure;
  pipeline->pixel_shader =
      Link(d, pipeline->fragment.get(), pipeline->vertex.get(), &link_failure);
  if (pipeline->pixel_shader == nullptr) {
    SetError(error, error_capacity, link_failure);
    return 0;
  }
  // Direct3D takes the sample count and the depth format from the targets,
  // and the topology at each draw.
  w += 4;
  pipeline->polygon_mode = *w++;

  D3D11_BLEND_DESC blend = {};
  blend.IndependentBlendEnable = TRUE;
  uint32_t color_count = *w++;
  for (uint32_t i = 0; i < 8; i++) {
    blend.RenderTarget[i].SrcBlend = D3D11_BLEND_ONE;
    blend.RenderTarget[i].DestBlend = D3D11_BLEND_ZERO;
    blend.RenderTarget[i].BlendOp = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[i].SrcBlendAlpha = D3D11_BLEND_ONE;
    blend.RenderTarget[i].DestBlendAlpha = D3D11_BLEND_ZERO;
    blend.RenderTarget[i].BlendOpAlpha = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[i].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
  }
  for (uint32_t i = 0; i < color_count; i++) {
    const uint32_t* c = w;
    w += 8;
    if (i >= 8)
      continue;
    blend.RenderTarget[i].BlendEnable = c[1] != 0;
    blend.RenderTarget[i].SrcBlend = BlendOf(c[2], false);
    blend.RenderTarget[i].DestBlend = BlendOf(c[3], false);
    blend.RenderTarget[i].BlendOp = BlendOpOf(c[4]);
    blend.RenderTarget[i].SrcBlendAlpha = BlendOf(c[5], true);
    blend.RenderTarget[i].DestBlendAlpha = BlendOf(c[6], true);
    blend.RenderTarget[i].BlendOpAlpha = BlendOpOf(c[7]);
  }
  if (FAILED(d->device->CreateBlendState(&blend, &pipeline->blend))) {
    SetError(error, error_capacity, "Direct3D refused the blend state.");
    return 0;
  }

  uint32_t buffer_count = *w++;
  bool instanced[kMaxStreams] = {};
  for (uint32_t i = 0; i < buffer_count; i++) {
    uint32_t slot = *w++;
    uint32_t stride = *w++;
    uint32_t step = *w++;
    if (slot >= kMaxStreams)
      continue;
    pipeline->strides[slot] = stride;
    instanced[slot] = step == 1;
  }
  uint32_t attribute_count = *w++;
  std::vector<D3D11_INPUT_ELEMENT_DESC> elements(attribute_count);
  for (D3D11_INPUT_ELEMENT_DESC& element : elements) {
    // SPIRV-Cross names every vertex input TEXCOORD, numbered by location.
    element.SemanticName = "TEXCOORD";
    element.SemanticIndex = *w++;
    element.Format = VertexFormatOf(*w++);
    element.AlignedByteOffset = *w++;
    element.InputSlot = *w++;
    bool per_instance =
        element.InputSlot < kMaxStreams && instanced[element.InputSlot];
    element.InputSlotClass = per_instance ? D3D11_INPUT_PER_INSTANCE_DATA
                                          : D3D11_INPUT_PER_VERTEX_DATA;
    element.InstanceDataStepRate = per_instance ? 1 : 0;
  }
  if (!elements.empty() &&
      FAILED(d->device->CreateInputLayout(
          elements.data(), static_cast<UINT>(elements.size()),
          pipeline->vertex->bytecode.data(), pipeline->vertex->bytecode.size(),
          &pipeline->layout))) {
    SetError(error, error_capacity,
             "The vertex layout does not cover what the vertex shader reads.");
    return 0;
  }

  uint32_t block_count = *w++;
  for (uint32_t i = 0; i < block_count; i++) {
    Binding binding;
    binding.index = *w++;
    binding.stage = *w++;
    binding.size = *w++;
    if (binding.index < kMaxBindings && binding.stage < 2) {
      pipeline->bindings.push_back(binding);
    }
  }
  uint32_t texture_count = *w++;
  for (uint32_t i = 0; i < texture_count; i++) {
    Binding binding;
    binding.index = *w++;
    binding.stage = *w++;
    w++;  // The texture type, which the compiled shader already fixes.
    binding.texture = true;
    if (binding.index < kMaxBindings && binding.stage < 2) {
      pipeline->bindings.push_back(binding);
    }
  }
  return d->pipelines.Add(std::move(pipeline));
}

void sn_render_pipeline_release(void* device, uint32_t handle) {
  AsDevice(device)->pipelines.Remove(handle);
}

uint32_t sn_window_create(void* device,
                          const char* title,
                          uint32_t width,
                          uint32_t height,
                          char* error,
                          uint32_t error_capacity) {
  Device* d = AsDevice(device);
  auto window = std::make_shared<Window>();
  wchar_t wide[256] = L"";
  MultiByteToWideChar(CP_UTF8, 0, title, -1, wide, 256);
  std::promise<bool> opened;
  std::future<bool> result = opened.get_future();
  window->thread = std::thread(RunWindow, window.get(), std::wstring(wide),
                               width, height, &opened);
  if (!result.get()) {
    window->thread.join();
    SetError(error, error_capacity, "Windows could not create the window.");
    return 0;
  }
  std::string failure = CreateSwapChain(d, window.get());
  if (!failure.empty()) {
    PostMessageW(window->hwnd, kCloseMessage, 0, 0);
    window->thread.join();
    SetError(error, error_capacity, failure);
    return 0;
  }
  return d->windows.Add(std::move(window));
}

void sn_window_destroy(void* device, uint32_t handle) {
  Device* d = AsDevice(device);
  std::shared_ptr<Window> window = d->windows.Get(handle);
  if (window == nullptr)
    return;
  d->windows.Remove(handle);
  {
    std::lock_guard<std::mutex> lock(window->mutex);
    window->waiter = nullptr;
  }
  // Nothing of the swap chain may outlive the window it draws on.
  d->context->ClearState();
  window->swap_chain.Reset();
  PostMessageW(window->hwnd, kCloseMessage, 0, 0);
  window->thread.join();
  if (window->frame_latency != nullptr)
    CloseHandle(window->frame_latency);
}

void sn_window_metrics(void* device, uint32_t handle, uint32_t* out) {
  std::shared_ptr<Window> window = AsDevice(device)->windows.Get(handle);
  if (window == nullptr) {
    std::memset(out, 0, 6 * sizeof(uint32_t));
    return;
  }
  out[0] = window->width;
  out[1] = window->height;
  out[2] = window->dpi;
  out[3] = window->focused;
  out[5] = window->minimized;
  std::lock_guard<std::mutex> lock(window->mutex);
  out[4] = window->frame_ready;
}

uint32_t sn_window_poll(void* device,
                        uint32_t handle,
                        uint32_t* out,
                        uint32_t capacity) {
  std::shared_ptr<Window> window = AsDevice(device)->windows.Get(handle);
  if (window == nullptr)
    return 0;
  std::lock_guard<std::mutex> lock(window->mutex);
  size_t count = std::min<size_t>(window->events.size(),
                                  capacity - capacity % SN_EVENT_WORDS);
  std::memcpy(out, window->events.data(), count * sizeof(uint32_t));
  window->events.erase(window->events.begin(), window->events.begin() + count);
  return static_cast<uint32_t>(count);
}

void sn_window_wait(void* device,
                    uint32_t handle,
                    sn_completion_fn callback,
                    uint64_t token) {
  std::shared_ptr<Window> window = AsDevice(device)->windows.Get(handle);
  if (window == nullptr)
    return;
  {
    std::lock_guard<std::mutex> lock(window->mutex);
    window->waiter = callback;
    window->waiter_token = token;
  }
  PostMessageW(window->hwnd, kWakeMessage, 0, 0);
}

int32_t sn_submit(void* device,
                  const uint32_t* words,
                  uint64_t count,
                  sn_completion_fn callback,
                  uint64_t token,
                  char* error,
                  uint32_t error_capacity) {
  Device* d = AsDevice(device);
  auto pass = std::make_unique<PassState>();
  std::string failure;
  UINT stencil_reference = 0;
  uint32_t depth_words[15] = {};
  bool has_index_buffer = false;

  const uint32_t* w = words;
  const uint32_t* end = words + count;
  while (w < end && failure.empty()) {
    uint32_t opcode = w[0] & 0xFFFF;
    uint32_t length = w[0] >> 16;
    if (length == 0 || w + length > end) {
      failure = "The command stream is malformed.";
      break;
    }
    const uint32_t* a = w + 1;
    if (opcode != SN_OP_BEGIN_RENDER_PASS &&
        opcode != SN_OP_COPY_BUFFER_TO_TEXTURE && opcode != SN_OP_END_PASS &&
        opcode != SN_OP_PRESENT && !pass->open) {
      failure = "A pass command was recorded outside a render pass.";
      break;
    }
    switch (opcode) {
      case SN_OP_BEGIN_RENDER_PASS:
        EndRenderPass(d, pass.get());
        has_index_buffer = false;
        stencil_reference = 0;
        failure = BeginRenderPass(d, a, pass.get());
        if (failure.empty()) {
          // A pass starts with no depth test, no depth write and no stencil.
          const uint32_t initial[15] = {1,    0, 0, 1, 0, 0,    0,   0xFF,
                                        0xFF, 1, 0, 0, 0, 0xFF, 0xFF};
          std::memcpy(depth_words, initial, sizeof(depth_words));
          ApplyDepthState(d, pass.get(), depth_words, 0);
        }
        break;
      case SN_OP_END_PASS:
        EndRenderPass(d, pass.get());
        break;
      case SN_OP_SET_PIPELINE: {
        std::shared_ptr<Pipeline> pipeline = d->pipelines.Get(a[0]);
        if (pipeline == nullptr) {
          failure = "A pipeline was released.";
          break;
        }
        d->context->VSSetShader(pipeline->vertex->vertex_shader.Get(), nullptr,
                                0);
        d->context->PSSetShader(pipeline->pixel_shader.Get(), nullptr, 0);
        d->context->IASetInputLayout(pipeline->layout.Get());
        const float factor[4] = {0, 0, 0, 0};
        d->context->OMSetBlendState(pipeline->blend.Get(), factor, 0xFFFFFFFF);
        pass->pipeline = pipeline;
        pass->bindings_dirty = true;
        pass->raster_dirty = true;
        break;
      }
      case SN_OP_SET_DEPTH_STENCIL:
        std::memcpy(depth_words, a, sizeof(depth_words));
        ApplyDepthState(d, pass.get(), depth_words, stencil_reference);
        break;
      case SN_OP_SET_VERTEX_BUFFER: {
        std::shared_ptr<Buffer> buffer = d->buffers.Get(a[1]);
        if (buffer == nullptr) {
          failure = "A vertex buffer was released.";
          break;
        }
        if (a[0] >= kMaxStreams)
          break;
        pass->streams[a[0]] = {buffer, Wide(a + 2)};
        pass->bindings_dirty = true;
        break;
      }
      case SN_OP_SET_INDEX_BUFFER: {
        std::shared_ptr<Buffer> buffer = d->buffers.Get(a[0]);
        if (buffer == nullptr) {
          failure = "An index buffer was released.";
          break;
        }
        d->context->IASetIndexBuffer(
            Bound(d, buffer.get(), false),
            a[3] == 1 ? DXGI_FORMAT_R32_UINT : DXGI_FORMAT_R16_UINT,
            static_cast<UINT>(Wide(a + 1)));
        has_index_buffer = true;
        break;
      }
      case SN_OP_SET_UNIFORM: {
        std::shared_ptr<Buffer> buffer = d->buffers.Get(a[2]);
        if (buffer == nullptr) {
          failure = "A uniform buffer was released.";
          break;
        }
        if (a[0] >= 2 || a[1] >= kMaxBindings)
          break;
        pass->uniforms[a[0]][a[1]] = {buffer, Wide(a + 3), a[5]};
        pass->bindings_dirty = true;
        break;
      }
      case SN_OP_SET_TEXTURE: {
        std::shared_ptr<Texture> texture = d->textures.Get(a[2]);
        if (texture == nullptr) {
          failure = "A bound texture was released.";
          break;
        }
        if (a[0] >= 2 || a[1] >= kMaxBindings)
          break;
        pass->textures[a[0]][a[1]] = {texture, a[3]};
        pass->bindings_dirty = true;
        break;
      }
      case SN_OP_SET_VIEWPORT: {
        D3D11_VIEWPORT viewport = {Float(a[0]), Float(a[1]), Float(a[2]),
                                   Float(a[3]), Float(a[4]), Float(a[5])};
        d->context->RSSetViewports(1, &viewport);
        break;
      }
      case SN_OP_SET_SCISSOR: {
        D3D11_RECT rect = {static_cast<LONG>(a[0]), static_cast<LONG>(a[1]),
                           static_cast<LONG>(a[0] + a[2]),
                           static_cast<LONG>(a[1] + a[3])};
        d->context->RSSetScissorRects(1, &rect);
        break;
      }
      case SN_OP_SET_CULL_MODE:
        pass->cull = a[0];
        pass->raster_dirty = true;
        break;
      case SN_OP_SET_WINDING:
        pass->winding = a[0];
        pass->raster_dirty = true;
        break;
      case SN_OP_SET_POLYGON_MODE:
        // Carried by the pipeline variant.
        break;
      case SN_OP_SET_STENCIL_REFERENCE:
        stencil_reference = a[0];
        ApplyDepthState(d, pass.get(), depth_words, stencil_reference);
        break;
      case SN_OP_DRAW:
      case SN_OP_DRAW_INDEXED:
        if (opcode == SN_OP_DRAW_INDEXED && !has_index_buffer) {
          failure = "An indexed draw has no index buffer.";
          break;
        }
        failure = ApplyBindings(d, pass.get());
        if (!failure.empty())
          break;
        ApplyRasterState(d, pass.get());
        d->context->IASetPrimitiveTopology(TopologyOf(a[0]));
        if (opcode == SN_OP_DRAW) {
          d->context->DrawInstanced(a[1], a[2], 0, 0);
        } else {
          d->context->DrawIndexedInstanced(a[1], a[2], 0, 0, 0);
        }
        break;
      case SN_OP_COPY_BUFFER_TO_TEXTURE: {
        EndRenderPass(d, pass.get());
        std::shared_ptr<Buffer> buffer = d->buffers.Get(a[0]);
        std::shared_ptr<Texture> texture = d->textures.Get(a[3]);
        if (buffer == nullptr || texture == nullptr || texture->texel == 0) {
          failure = "A buffer to texture copy names a missing resource.";
          break;
        }
        bool volume = texture->type == 5;
        D3D11_BOX box = {a[4],        a[5],        volume ? a[9] : 0,
                         a[4] + a[6], a[5] + a[7], volume ? a[9] + 1 : 1};
        uint32_t row = a[6] * texture->texel;
        d->context->UpdateSubresource(
            texture->resource.Get(),
            volume ? a[8] : Subresource(texture.get(), a[8], a[9]), &box,
            buffer->shadow + Wide(a + 1), row, row * a[7]);
        break;
      }
      case SN_OP_PRESENT: {
        EndRenderPass(d, pass.get());
        std::shared_ptr<Window> window = d->windows.Get(a[0]);
        std::shared_ptr<Texture> texture = d->textures.Get(a[1]);
        if (window == nullptr || texture == nullptr) {
          failure = "A present names a closed window or a released texture.";
          break;
        }
        failure = Present(d, window.get(), texture.get());
        break;
      }
      default:
        failure = "Unknown opcode " + std::to_string(opcode) + ".";
        break;
    }
    w += length;
  }
  EndRenderPass(d, pass.get());
  if (!failure.empty()) {
    SetError(error, error_capacity, failure);
    return 1;
  }
  PrintMessages(d);
  if (callback == nullptr) {
    d->context->Flush();
    return 0;
  }
  Pending pending;
  pending.completion = callback;
  pending.token = token;
  // Windows flushes and then signals the event once the GPU has finished
  // everything sent so far.
  HANDLE done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (done != nullptr && d->dxgi != nullptr &&
      SUCCEEDED(d->dxgi->EnqueueSetEvent(done))) {
    pending.done = done;
  } else {
    if (done != nullptr)
      CloseHandle(done);
    D3D11_QUERY_DESC query = {D3D11_QUERY_EVENT, 0};
    if (SUCCEEDED(d->device->CreateQuery(&query, &pending.query))) {
      d->context->End(pending.query.Get());
    }
    d->context->Flush();
  }
  Report(d, std::move(pending));
  return 0;
}

}  // extern "C"
