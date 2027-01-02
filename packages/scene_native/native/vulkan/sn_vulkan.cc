// The Vulkan shim for scene_native. See ../sn_abi.h for the contract.
//
// It targets Vulkan 1.3, for dynamic rendering and dynamic raster state, plus
// push descriptors. Every entry point is called from the Dart isolate that
// owns the device, one call at a time. A waiter thread watches the fences of
// submitted work and fires the completion and readback callbacks, which are
// Dart listener callbacks. Nothing else runs on that thread, so command
// pools and handle tables are only ever touched by the caller.
//
// Clip space matches the engine's other backends. Y points up, which Vulkan
// gets from a viewport of negative height, and depth runs from 0 to 1.

#include <vulkan/vulkan.h>

#include <atomic>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "../sn_abi.h"

namespace {

constexpr uint32_t kMaxBindings = 128;

void SetError(char* out, uint32_t capacity, const std::string& message) {
  if (out == nullptr || capacity == 0) return;
  std::snprintf(out, capacity, "%s", message.c_str());
}

// Slots of owned objects addressed by handles that carry a generation, so a
// handle used after release resolves to null.
template <typename T>
class Table {
 public:
  uint32_t Add(std::unique_ptr<T> object) {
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

  T* Get(uint32_t handle) const {
    uint32_t slot = handle & 0xFFFFFF;
    if (slot == 0 || slot > slots_.size()) return nullptr;
    if (generations_[slot - 1] != static_cast<uint8_t>(handle >> 24)) {
      return nullptr;
    }
    return slots_[slot - 1].get();
  }

  std::unique_ptr<T> Remove(uint32_t handle) {
    if (Get(handle) == nullptr) return nullptr;
    uint32_t index = (handle & 0xFFFFFF) - 1;
    generations_[index]++;
    free_.push_back(index);
    return std::move(slots_[index]);
  }

 private:
  std::vector<std::unique_ptr<T>> slots_;
  std::vector<uint8_t> generations_;
  std::vector<uint32_t> free_;
};

struct Buffer {
  VkBuffer buffer = VK_NULL_HANDLE;
  VkDeviceMemory memory = VK_NULL_HANDLE;
  VkDeviceSize size = 0;
  void* mapped = nullptr;
};

struct Texture {
  VkImage image = VK_NULL_HANDLE;
  VkDeviceMemory memory = VK_NULL_HANDLE;
  VkFormat format = VK_FORMAT_UNDEFINED;
  uint32_t type = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t depth = 1;
  uint32_t layers = 1;
  uint32_t mips = 1;
  uint32_t samples = 1;
  uint32_t usage = 0;
  uint32_t texel = 0;
  VkImageAspectFlags aspect = 0;
  // The layout the image is in whenever no command is using it.
  VkImageLayout resting = VK_IMAGE_LAYOUT_UNDEFINED;
  bool initialized = false;
  bool alphaOnly = false;
  VkImageView sampled = VK_NULL_HANDLE;
  std::unordered_map<uint64_t, VkImageView> attachments;
};

struct Shader {
  VkShaderModule module = VK_NULL_HANDLE;
};

struct Binding {
  uint32_t index = 0;
  uint32_t size = 0;
  bool texture = false;
};

struct Pipeline {
  VkPipeline pipeline = VK_NULL_HANDLE;
  VkPipelineLayout layout = VK_NULL_HANDLE;
  VkDescriptorSetLayout set_layout = VK_NULL_HANDLE;
  std::vector<Binding> bindings;
};

// Work the GPU has been handed and has not finished.
struct Pending {
  VkFence fence = VK_NULL_HANDLE;
  VkCommandBuffer commands = VK_NULL_HANDLE;
  uint64_t serial = 0;
  std::function<void(bool)> done;
};

struct Device {
  VkInstance instance = VK_NULL_HANDLE;
  VkDebugUtilsMessengerEXT messenger = VK_NULL_HANDLE;
  VkPhysicalDevice physical = VK_NULL_HANDLE;
  VkDevice device = VK_NULL_HANDLE;
  VkQueue queue = VK_NULL_HANDLE;
  uint32_t queue_family = 0;
  VkCommandPool pool = VK_NULL_HANDLE;
  VkPhysicalDeviceMemoryProperties memory = {};
  VkPhysicalDeviceProperties properties = {};
  bool anisotropy = false;
  bool wireframe = false;
  // Not a core entry point at 1.3, so the loader does not export it.
  PFN_vkCmdPushDescriptorSetKHR push_descriptors = nullptr;
  VkFormat depth24 = VK_FORMAT_D32_SFLOAT_S8_UINT;

  Table<Buffer> buffers;
  Table<Texture> textures;
  Table<Shader> shaders;
  Table<Pipeline> pipelines;
  std::unordered_map<uint32_t, VkSampler> samplers;
  std::vector<Texture*> uninitialized;

  // Objects released while the GPU may still read them, destroyed once the
  // work submitted before their release is done.
  std::deque<std::pair<uint64_t, std::function<void()>>> garbage;
  uint64_t submitted = 0;
  std::atomic<uint64_t> completed{0};

  std::mutex mutex;
  std::condition_variable wake;
  std::deque<Pending> pending;
  std::vector<Pending> retired;
  bool stopping = false;
  std::thread waiter;
};

Device* AsDevice(void* device) {
  return static_cast<Device*>(device);
}

// Indexed by scene_core's PixelFormat.
VkFormat FormatOf(const Device* d, uint32_t format) {
  static const VkFormat kFormats[] = {
      VK_FORMAT_UNDEFINED,
      VK_FORMAT_R8_UNORM,  // Alpha only, swizzled in the sampling view.
      VK_FORMAT_R8_UNORM,
      VK_FORMAT_R8G8_UNORM,
      VK_FORMAT_R8G8B8A8_UNORM,
      VK_FORMAT_R8G8B8A8_SRGB,
      VK_FORMAT_B8G8R8A8_UNORM,
      VK_FORMAT_B8G8R8A8_SRGB,
      VK_FORMAT_R32G32B32A32_SFLOAT,
      VK_FORMAT_R16G16B16A16_SFLOAT,
      VK_FORMAT_R32_SFLOAT,
      // TODO(native-vulkan-xr): the extended range formats have no Vulkan
      // twin. Map them to a wide float format where a target asks for one.
      VK_FORMAT_UNDEFINED,
      VK_FORMAT_UNDEFINED,
      VK_FORMAT_UNDEFINED,
      VK_FORMAT_S8_UINT,
      VK_FORMAT_D24_UNORM_S8_UINT,
      VK_FORMAT_D32_SFLOAT_S8_UINT,
      VK_FORMAT_BC1_RGBA_UNORM_BLOCK,
      VK_FORMAT_BC1_RGBA_SRGB_BLOCK,
      VK_FORMAT_BC3_UNORM_BLOCK,
      VK_FORMAT_BC3_SRGB_BLOCK,
      VK_FORMAT_BC5_UNORM_BLOCK,
      VK_FORMAT_BC7_UNORM_BLOCK,
      VK_FORMAT_BC7_SRGB_BLOCK,
      VK_FORMAT_ETC2_R8G8B8_UNORM_BLOCK,
      VK_FORMAT_ETC2_R8G8B8_SRGB_BLOCK,
      VK_FORMAT_ETC2_R8G8B8A8_UNORM_BLOCK,
      VK_FORMAT_ETC2_R8G8B8A8_SRGB_BLOCK,
      VK_FORMAT_ASTC_4x4_UNORM_BLOCK,
      VK_FORMAT_ASTC_4x4_SRGB_BLOCK,
      VK_FORMAT_ASTC_8x8_UNORM_BLOCK,
      VK_FORMAT_ASTC_8x8_SRGB_BLOCK,
      VK_FORMAT_ASTC_4x4_SFLOAT_BLOCK,
      VK_FORMAT_ASTC_8x8_SFLOAT_BLOCK,
      VK_FORMAT_R16_SFLOAT,
      VK_FORMAT_R16G16_SFLOAT,
      VK_FORMAT_R16_UNORM,
      VK_FORMAT_R16_SNORM,
      VK_FORMAT_R16G16_UNORM,
      VK_FORMAT_R16G16_SNORM,
      VK_FORMAT_R16G16B16A16_UNORM,
  };
  if (format >= sizeof(kFormats) / sizeof(kFormats[0])) {
    return VK_FORMAT_UNDEFINED;
  }
  // Few desktop GPUs have 24-bit depth, so it is widened where missing.
  if (kFormats[format] == VK_FORMAT_D24_UNORM_S8_UINT) return d->depth24;
  return kFormats[format];
}

// Bytes per texel of an uncompressed color format, or 0.
uint32_t BytesPerTexel(VkFormat format) {
  switch (format) {
    case VK_FORMAT_R8_UNORM:
      return 1;
    case VK_FORMAT_R8G8_UNORM:
    case VK_FORMAT_R16_SFLOAT:
    case VK_FORMAT_R16_UNORM:
    case VK_FORMAT_R16_SNORM:
      return 2;
    case VK_FORMAT_R8G8B8A8_UNORM:
    case VK_FORMAT_R8G8B8A8_SRGB:
    case VK_FORMAT_B8G8R8A8_UNORM:
    case VK_FORMAT_B8G8R8A8_SRGB:
    case VK_FORMAT_R32_SFLOAT:
    case VK_FORMAT_R16G16_SFLOAT:
    case VK_FORMAT_R16G16_UNORM:
    case VK_FORMAT_R16G16_SNORM:
      return 4;
    case VK_FORMAT_R16G16B16A16_SFLOAT:
    case VK_FORMAT_R16G16B16A16_UNORM:
      return 8;
    case VK_FORMAT_R32G32B32A32_SFLOAT:
      return 16;
    default:
      return 0;
  }
}

VkImageAspectFlags AspectOf(VkFormat format) {
  switch (format) {
    case VK_FORMAT_S8_UINT:
      return VK_IMAGE_ASPECT_STENCIL_BIT;
    case VK_FORMAT_D24_UNORM_S8_UINT:
    case VK_FORMAT_D32_SFLOAT_S8_UINT:
      return VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT;
    case VK_FORMAT_D32_SFLOAT:
      return VK_IMAGE_ASPECT_DEPTH_BIT;
    default:
      return VK_IMAGE_ASPECT_COLOR_BIT;
  }
}

VkCompareOp CompareOf(uint32_t value) {
  static const VkCompareOp kCompare[] = {
      VK_COMPARE_OP_NEVER,         VK_COMPARE_OP_ALWAYS,
      VK_COMPARE_OP_LESS,          VK_COMPARE_OP_EQUAL,
      VK_COMPARE_OP_LESS_OR_EQUAL, VK_COMPARE_OP_GREATER,
      VK_COMPARE_OP_NOT_EQUAL,     VK_COMPARE_OP_GREATER_OR_EQUAL,
  };
  return value < 8 ? kCompare[value] : VK_COMPARE_OP_ALWAYS;
}

VkStencilOp StencilOpOf(uint32_t value) {
  static const VkStencilOp kOps[] = {
      VK_STENCIL_OP_KEEP,
      VK_STENCIL_OP_ZERO,
      VK_STENCIL_OP_REPLACE,
      VK_STENCIL_OP_INCREMENT_AND_CLAMP,
      VK_STENCIL_OP_DECREMENT_AND_CLAMP,
      VK_STENCIL_OP_INVERT,
      VK_STENCIL_OP_INCREMENT_AND_WRAP,
      VK_STENCIL_OP_DECREMENT_AND_WRAP,
  };
  return value < 8 ? kOps[value] : VK_STENCIL_OP_KEEP;
}

VkBlendFactor BlendFactorOf(uint32_t value) {
  static const VkBlendFactor kFactors[] = {
      VK_BLEND_FACTOR_ZERO,
      VK_BLEND_FACTOR_ONE,
      VK_BLEND_FACTOR_SRC_COLOR,
      VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
      VK_BLEND_FACTOR_SRC_ALPHA,
      VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
      VK_BLEND_FACTOR_DST_COLOR,
      VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR,
      VK_BLEND_FACTOR_DST_ALPHA,
      VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA,
      VK_BLEND_FACTOR_SRC_ALPHA_SATURATE,
      VK_BLEND_FACTOR_CONSTANT_COLOR,
      VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR,
      VK_BLEND_FACTOR_CONSTANT_ALPHA,
      VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_ALPHA,
  };
  return value < 15 ? kFactors[value] : VK_BLEND_FACTOR_ONE;
}

VkBlendOp BlendOpOf(uint32_t value) {
  switch (value) {
    case 1:
      return VK_BLEND_OP_SUBTRACT;
    case 2:
      return VK_BLEND_OP_REVERSE_SUBTRACT;
    default:
      return VK_BLEND_OP_ADD;
  }
}

VkPrimitiveTopology TopologyOf(uint32_t primitive) {
  static const VkPrimitiveTopology kTopologies[] = {
      VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
      VK_PRIMITIVE_TOPOLOGY_LINE_LIST,     VK_PRIMITIVE_TOPOLOGY_LINE_STRIP,
      VK_PRIMITIVE_TOPOLOGY_POINT_LIST,
  };
  return primitive < 5 ? kTopologies[primitive]
                       : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
}

VkFormat VertexFormatOf(uint32_t value) {
  static const VkFormat kFormats[] = {
      VK_FORMAT_R32_SFLOAT,       VK_FORMAT_R32G32_SFLOAT,
      VK_FORMAT_R32G32B32_SFLOAT, VK_FORMAT_R32G32B32A32_SFLOAT,
      VK_FORMAT_R32_UINT,         VK_FORMAT_R32G32_UINT,
      VK_FORMAT_R32G32B32_UINT,   VK_FORMAT_R32G32B32A32_UINT,
      VK_FORMAT_R32_SINT,         VK_FORMAT_R32G32_SINT,
      VK_FORMAT_R32G32B32_SINT,   VK_FORMAT_R32G32B32A32_SINT,
  };
  return value < 12 ? kFormats[value] : VK_FORMAT_UNDEFINED;
}

VkSamplerAddressMode AddressModeOf(uint32_t value) {
  switch (value) {
    case 1:
      return VK_SAMPLER_ADDRESS_MODE_REPEAT;
    case 2:
      return VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT;
    default:
      return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
  }
}

uint32_t MipSize(uint32_t base, uint32_t mip) {
  uint32_t size = base >> mip;
  return size < 1 ? 1 : size;
}

bool FindMemory(const Device* d,
                uint32_t type_bits,
                VkMemoryPropertyFlags flags,
                uint32_t* index) {
  for (uint32_t i = 0; i < d->memory.memoryTypeCount; i++) {
    if ((type_bits & (1u << i)) != 0 &&
        (d->memory.memoryTypes[i].propertyFlags & flags) == flags) {
      *index = i;
      return true;
    }
  }
  return false;
}

// Destroys what the GPU has finished with, and reclaims finished command
// buffers. Called at the top of every entry point that touches the device.
void Collect(Device* d) {
  std::vector<Pending> retired;
  {
    std::lock_guard<std::mutex> lock(d->mutex);
    retired.swap(d->retired);
  }
  for (Pending& done : retired) {
    vkDestroyFence(d->device, done.fence, nullptr);
    vkFreeCommandBuffers(d->device, d->pool, 1, &done.commands);
  }
  uint64_t completed = d->completed.load();
  while (!d->garbage.empty() && d->garbage.front().first <= completed) {
    d->garbage.front().second();
    d->garbage.pop_front();
  }
}

// Runs [destroy] once everything submitted so far has finished.
void Defer(Device* d, std::function<void()> destroy) {
  d->garbage.emplace_back(d->submitted, std::move(destroy));
}

void WaiterMain(Device* d) {
  for (;;) {
    Pending next;
    {
      std::unique_lock<std::mutex> lock(d->mutex);
      d->wake.wait(lock, [d] { return d->stopping || !d->pending.empty(); });
      if (d->pending.empty()) return;
      next = std::move(d->pending.front());
      d->pending.pop_front();
    }
    VkResult result =
        vkWaitForFences(d->device, 1, &next.fence, VK_TRUE, UINT64_MAX);
    // The callback runs before the work counts as finished, since it may
    // read memory whose release is waiting on exactly that.
    if (next.done) next.done(result == VK_SUCCESS);
    next.done = nullptr;
    d->completed.store(next.serial);
    std::lock_guard<std::mutex> lock(d->mutex);
    d->retired.push_back(std::move(next));
  }
}

VkCommandBuffer BeginCommands(Device* d) {
  VkCommandBufferAllocateInfo info = {
      VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
  info.commandPool = d->pool;
  info.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
  info.commandBufferCount = 1;
  VkCommandBuffer commands = VK_NULL_HANDLE;
  if (vkAllocateCommandBuffers(d->device, &info, &commands) != VK_SUCCESS) {
    return VK_NULL_HANDLE;
  }
  VkCommandBufferBeginInfo begin = {VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  vkBeginCommandBuffer(commands, &begin);
  return commands;
}

// Ends and submits [commands]. [done] runs on the waiter thread.
bool Submit(Device* d, VkCommandBuffer commands, std::function<void(bool)> done) {
  vkEndCommandBuffer(commands);
  VkFenceCreateInfo fence_info = {VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
  VkFence fence = VK_NULL_HANDLE;
  vkCreateFence(d->device, &fence_info, nullptr, &fence);
  VkSubmitInfo submit = {VK_STRUCTURE_TYPE_SUBMIT_INFO};
  submit.commandBufferCount = 1;
  submit.pCommandBuffers = &commands;
  if (vkQueueSubmit(d->queue, 1, &submit, fence) != VK_SUCCESS) {
    vkDestroyFence(d->device, fence, nullptr);
    vkFreeCommandBuffers(d->device, d->pool, 1, &commands);
    return false;
  }
  Pending pending;
  pending.fence = fence;
  pending.commands = commands;
  pending.serial = ++d->submitted;
  pending.done = std::move(done);
  {
    std::lock_guard<std::mutex> lock(d->mutex);
    d->pending.push_back(std::move(pending));
  }
  d->wake.notify_one();
  return true;
}

VkAccessFlags AccessOf(VkImageLayout layout) {
  switch (layout) {
    case VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL:
      return VK_ACCESS_COLOR_ATTACHMENT_READ_BIT |
             VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
    case VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL:
      return VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT |
             VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
    case VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL:
    case VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL:
      return VK_ACCESS_SHADER_READ_BIT;
    case VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL:
      return VK_ACCESS_TRANSFER_READ_BIT;
    case VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL:
      return VK_ACCESS_TRANSFER_WRITE_BIT;
    case VK_IMAGE_LAYOUT_GENERAL:
      return VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
    default:
      return 0;
  }
}

// Moves one mip of one layer, or the whole image when [mip] is UINT32_MAX,
// between layouts.
// TODO(native-vulkan-barriers): the stage masks cover every stage, which is
// always correct and never tight. Narrow them per layout once a profile
// says the waits matter.
void Transition(VkCommandBuffer commands,
                const Texture* texture,
                uint32_t mip,
                uint32_t layer,
                VkImageLayout from,
                VkImageLayout to) {
  if (from == to) return;
  VkImageMemoryBarrier barrier = {VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
  barrier.srcAccessMask = AccessOf(from);
  barrier.dstAccessMask = AccessOf(to);
  barrier.oldLayout = from;
  barrier.newLayout = to;
  barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
  barrier.image = texture->image;
  barrier.subresourceRange.aspectMask = texture->aspect;
  if (mip == UINT32_MAX) {
    barrier.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS;
    barrier.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS;
  } else {
    barrier.subresourceRange.baseMipLevel = mip;
    barrier.subresourceRange.levelCount = 1;
    // A volume has one layer, and its slices are not layers.
    barrier.subresourceRange.baseArrayLayer = texture->type == 5 ? 0 : layer;
    barrier.subresourceRange.layerCount = 1;
  }
  vkCmdPipelineBarrier(commands, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                       VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, nullptr, 0,
                       nullptr, 1, &barrier);
}

// Puts images created since the last command buffer into their resting
// layout. Recorded at the top of every command buffer.
void InitializeTextures(Device* d, VkCommandBuffer commands) {
  for (Texture* texture : d->uninitialized) {
    Transition(commands, texture, UINT32_MAX, 0, VK_IMAGE_LAYOUT_UNDEFINED,
               texture->resting);
    texture->initialized = true;
  }
  d->uninitialized.clear();
}

VkImageViewType ViewTypeOf(uint32_t type) {
  switch (type) {
    case 2:
      return VK_IMAGE_VIEW_TYPE_CUBE;
    case 4:
      return VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    case 5:
      return VK_IMAGE_VIEW_TYPE_3D;
    default:
      return VK_IMAGE_VIEW_TYPE_2D;
  }
}

// The view a render pass draws into, one mip of one layer or slice.
VkImageView AttachmentView(Device* d,
                           Texture* texture,
                           uint32_t mip,
                           uint32_t slice) {
  uint64_t key = (static_cast<uint64_t>(mip) << 32) | slice;
  auto found = texture->attachments.find(key);
  if (found != texture->attachments.end()) return found->second;
  VkImageViewCreateInfo info = {VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
  info.image = texture->image;
  info.viewType = VK_IMAGE_VIEW_TYPE_2D;
  info.format = texture->format;
  info.subresourceRange.aspectMask = texture->aspect;
  info.subresourceRange.baseMipLevel = mip;
  info.subresourceRange.levelCount = 1;
  info.subresourceRange.baseArrayLayer = slice;
  info.subresourceRange.layerCount = 1;
  VkImageView view = VK_NULL_HANDLE;
  vkCreateImageView(d->device, &info, nullptr, &view);
  texture->attachments[key] = view;
  return view;
}

VkSampler SamplerFor(Device* d, uint32_t key) {
  auto found = d->samplers.find(key);
  if (found != d->samplers.end()) return found->second;
  VkSamplerCreateInfo info = {VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
  info.minFilter = (key & 1) ? VK_FILTER_LINEAR : VK_FILTER_NEAREST;
  info.magFilter = (key & 2) ? VK_FILTER_LINEAR : VK_FILTER_NEAREST;
  info.mipmapMode = (key & 4) ? VK_SAMPLER_MIPMAP_MODE_LINEAR
                              : VK_SAMPLER_MIPMAP_MODE_NEAREST;
  info.addressModeU = AddressModeOf((key >> 4) & 3);
  info.addressModeV = AddressModeOf((key >> 6) & 3);
  // The interface has no depth address mode, so volumes follow the height.
  info.addressModeW = info.addressModeV;
  // A texture with one mip is sampled at its base level only.
  info.maxLod = (key & 8) ? VK_LOD_CLAMP_NONE : 0.0f;
  uint32_t anisotropy = (key >> 8) & 0xFF;
  if (d->anisotropy && anisotropy > 1) {
    info.anisotropyEnable = VK_TRUE;
    info.maxAnisotropy = static_cast<float>(anisotropy);
  }
  VkSampler sampler = VK_NULL_HANDLE;
  vkCreateSampler(d->device, &info, nullptr, &sampler);
  d->samplers[key] = sampler;
  return sampler;
}

void DestroyTexture(Device* d, Texture* texture) {
  for (auto& entry : texture->attachments) {
    vkDestroyImageView(d->device, entry.second, nullptr);
  }
  if (texture->sampled != VK_NULL_HANDLE) {
    vkDestroyImageView(d->device, texture->sampled, nullptr);
  }
  vkDestroyImage(d->device, texture->image, nullptr);
  vkFreeMemory(d->device, texture->memory, nullptr);
}

VKAPI_ATTR VkBool32 VKAPI_CALL OnDebugMessage(
    VkDebugUtilsMessageSeverityFlagBitsEXT severity,
    VkDebugUtilsMessageTypeFlagsEXT,
    const VkDebugUtilsMessengerCallbackDataEXT* data,
    void*) {
  if (severity >= VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT) {
    std::fprintf(stderr, "scene_native vulkan: %s\n", data->pMessage);
  }
  return VK_FALSE;
}

uint64_t Wide(const uint32_t* w) {
  return static_cast<uint64_t>(w[0]) | (static_cast<uint64_t>(w[1]) << 32);
}

float Float(uint32_t word) {
  float value;
  std::memcpy(&value, &word, sizeof(value));
  return value;
}

// What one stream's render pass has bound, pushed as descriptors at a draw.
struct PassState {
  Pipeline* pipeline = nullptr;
  bool descriptors_dirty = true;
  bool has_depth = false;
  uint32_t width = 0;
  uint32_t height = 0;
  VkDescriptorBufferInfo uniforms[kMaxBindings] = {};
  VkDescriptorImageInfo textures[kMaxBindings] = {};
  bool uniform_bound[kMaxBindings] = {};
  bool texture_bound[kMaxBindings] = {};
  // Attachments to return to their resting layout when the pass ends.
  struct Returned {
    Texture* texture;
    uint32_t mip;
    uint32_t slice;
    VkImageLayout layout;
  };
  std::vector<Returned> returned;
};

void SetFlippedViewport(VkCommandBuffer commands,
                        float x,
                        float y,
                        float width,
                        float height,
                        float near,
                        float far) {
  // A negative height turns Vulkan's clip space the right way up.
  VkViewport viewport = {x, y + height, width, -height, near, far};
  vkCmdSetViewport(commands, 0, 1, &viewport);
}

void EndRenderPass(VkCommandBuffer commands, PassState* pass, bool* open) {
  if (!*open) return;
  vkCmdEndRendering(commands);
  for (const PassState::Returned& entry : pass->returned) {
    Transition(commands, entry.texture, entry.mip, entry.slice, entry.layout,
               entry.texture->resting);
  }
  pass->returned.clear();
  *open = false;
}

// Takes an attachment out of its resting layout for the length of a pass.
VkImageView UseAttachment(Device* d,
                          VkCommandBuffer commands,
                          PassState* pass,
                          Texture* texture,
                          uint32_t mip,
                          uint32_t slice,
                          VkImageLayout layout) {
  Transition(commands, texture, mip, slice, texture->resting, layout);
  pass->returned.push_back({texture, mip, slice, layout});
  return AttachmentView(d, texture, mip, slice);
}

std::string BeginRenderPass(Device* d,
                            VkCommandBuffer commands,
                            const uint32_t* w,
                            PassState* pass) {
  *pass = PassState();
  VkRenderingAttachmentInfo colors[8] = {};
  uint32_t color_count = *w++;
  if (color_count > 8) return "A render pass has too many color attachments.";
  uint32_t width = 0;
  uint32_t height = 0;
  for (uint32_t i = 0; i < color_count; i++) {
    Texture* texture = d->textures.Get(w[0]);
    if (texture == nullptr) return "A color attachment was released.";
    width = MipSize(texture->width, w[1]);
    height = MipSize(texture->height, w[1]);
    VkRenderingAttachmentInfo& color = colors[i];
    color.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO;
    color.imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    color.imageView =
        UseAttachment(d, commands, pass, texture, w[1], w[2], color.imageLayout);
    color.loadOp = w[3] == 1   ? VK_ATTACHMENT_LOAD_OP_LOAD
                   : w[3] == 2 ? VK_ATTACHMENT_LOAD_OP_CLEAR
                               : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    color.storeOp = (w[4] == 1 || w[4] == 3) ? VK_ATTACHMENT_STORE_OP_STORE
                                            : VK_ATTACHMENT_STORE_OP_DONT_CARE;
    color.clearValue.color.float32[0] = Float(w[5]);
    color.clearValue.color.float32[1] = Float(w[6]);
    color.clearValue.color.float32[2] = Float(w[7]);
    color.clearValue.color.float32[3] = Float(w[8]);
    if (w[9] != 0) {
      Texture* resolve = d->textures.Get(w[9]);
      if (resolve == nullptr) return "A resolve attachment was released.";
      color.resolveMode = VK_RESOLVE_MODE_AVERAGE_BIT;
      color.resolveImageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
      color.resolveImageView = UseAttachment(d, commands, pass, resolve, 0, 0,
                                             color.resolveImageLayout);
    }
    w += 10;
  }
  VkRenderingAttachmentInfo depth = {VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
  VkRenderingAttachmentInfo stencil = {
      VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
  VkRenderingInfo info = {VK_STRUCTURE_TYPE_RENDERING_INFO};
  if (w[0] != 0) {
    Texture* texture = d->textures.Get(w[0]);
    if (texture == nullptr) return "The depth attachment was released.";
    width = MipSize(texture->width, w[1]);
    height = MipSize(texture->height, w[1]);
    VkImageLayout layout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
    VkImageView view =
        UseAttachment(d, commands, pass, texture, w[1], w[2], layout);
    if (texture->aspect & VK_IMAGE_ASPECT_DEPTH_BIT) {
      depth.imageView = view;
      depth.imageLayout = layout;
      depth.loadOp = w[3] == 1   ? VK_ATTACHMENT_LOAD_OP_LOAD
                     : w[3] == 2 ? VK_ATTACHMENT_LOAD_OP_CLEAR
                                 : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
      depth.storeOp = w[4] == 1 ? VK_ATTACHMENT_STORE_OP_STORE
                                : VK_ATTACHMENT_STORE_OP_DONT_CARE;
      depth.clearValue.depthStencil.depth = Float(w[5]);
      info.pDepthAttachment = &depth;
      pass->has_depth = true;
    }
    if (texture->aspect & VK_IMAGE_ASPECT_STENCIL_BIT) {
      stencil.imageView = view;
      stencil.imageLayout = layout;
      stencil.loadOp = w[6] == 1   ? VK_ATTACHMENT_LOAD_OP_LOAD
                       : w[6] == 2 ? VK_ATTACHMENT_LOAD_OP_CLEAR
                                   : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
      stencil.storeOp = w[7] == 1 ? VK_ATTACHMENT_STORE_OP_STORE
                                  : VK_ATTACHMENT_STORE_OP_DONT_CARE;
      stencil.clearValue.depthStencil.stencil = w[8];
      info.pStencilAttachment = &stencil;
    }
  }
  pass->width = width;
  pass->height = height;
  info.renderArea.extent = {width, height};
  info.layerCount = 1;
  info.colorAttachmentCount = color_count;
  info.pColorAttachments = colors;
  vkCmdBeginRendering(commands, &info);

  // Every pass starts from the same state, whatever the last one set.
  SetFlippedViewport(commands, 0, 0, static_cast<float>(width),
                     static_cast<float>(height), 0, 1);
  VkRect2D scissor = {{0, 0}, {width, height}};
  vkCmdSetScissor(commands, 0, 1, &scissor);
  vkCmdSetCullMode(commands, VK_CULL_MODE_NONE);
  vkCmdSetFrontFace(commands, VK_FRONT_FACE_CLOCKWISE);
  vkCmdSetPrimitiveTopology(commands, VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST);
  vkCmdSetDepthTestEnable(commands, VK_FALSE);
  vkCmdSetDepthWriteEnable(commands, VK_FALSE);
  vkCmdSetDepthCompareOp(commands, VK_COMPARE_OP_ALWAYS);
  vkCmdSetStencilTestEnable(commands, VK_FALSE);
  vkCmdSetStencilOp(commands, VK_STENCIL_FACE_FRONT_AND_BACK, VK_STENCIL_OP_KEEP,
                    VK_STENCIL_OP_KEEP, VK_STENCIL_OP_KEEP,
                    VK_COMPARE_OP_ALWAYS);
  vkCmdSetStencilCompareMask(commands, VK_STENCIL_FACE_FRONT_AND_BACK, 0xFF);
  vkCmdSetStencilWriteMask(commands, VK_STENCIL_FACE_FRONT_AND_BACK, 0xFF);
  vkCmdSetStencilReference(commands, VK_STENCIL_FACE_FRONT_AND_BACK, 0);
  return "";
}

// Pushes whatever the bound pipeline reads, if anything changed.
std::string PushDescriptors(Device* d,
                            VkCommandBuffer commands,
                            PassState* pass) {
  Pipeline* pipeline = pass->pipeline;
  if (pipeline == nullptr) return "A draw has no pipeline.";
  if (!pass->descriptors_dirty || pipeline->bindings.empty()) return "";
  std::vector<VkWriteDescriptorSet> writes;
  writes.reserve(pipeline->bindings.size());
  for (const Binding& binding : pipeline->bindings) {
    VkWriteDescriptorSet write = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
    write.dstBinding = binding.index;
    write.descriptorCount = 1;
    if (binding.texture) {
      if (!pass->texture_bound[binding.index]) {
        return "A draw samples a texture nothing was bound to.";
      }
      write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
      write.pImageInfo = &pass->textures[binding.index];
    } else {
      if (!pass->uniform_bound[binding.index]) {
        return "A draw reads a uniform block nothing was bound to.";
      }
      write.descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
      write.pBufferInfo = &pass->uniforms[binding.index];
    }
    writes.push_back(write);
  }
  d->push_descriptors(commands, VK_PIPELINE_BIND_POINT_GRAPHICS,
                      pipeline->layout, 0,
                      static_cast<uint32_t>(writes.size()), writes.data());
  pass->descriptors_dirty = false;
  return "";
}

}  // namespace

extern "C" {

uint32_t sn_abi_version(void) {
  return SN_ABI_VERSION;
}

uint32_t sn_api(void) {
  return SN_API_VULKAN;
}

void sn_free(void* memory) {
  std::free(memory);
}

void* sn_device_create(void) {
  auto d = std::make_unique<Device>();

  VkApplicationInfo app = {VK_STRUCTURE_TYPE_APPLICATION_INFO};
  app.pApplicationName = "scene_native";
  app.apiVersion = VK_API_VERSION_1_3;
  std::vector<const char*> layers;
  std::vector<const char*> instance_extensions;
  // Validation is for development. It needs the Khronos layer installed.
  const char* validate = std::getenv("SCENE_NATIVE_VALIDATION");
  bool validation = validate != nullptr && validate[0] == '1';
  if (validation) {
    layers.push_back("VK_LAYER_KHRONOS_validation");
    instance_extensions.push_back(VK_EXT_DEBUG_UTILS_EXTENSION_NAME);
  }
  VkInstanceCreateInfo instance_info = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  instance_info.pApplicationInfo = &app;
  instance_info.enabledLayerCount = static_cast<uint32_t>(layers.size());
  instance_info.ppEnabledLayerNames = layers.data();
  instance_info.enabledExtensionCount =
      static_cast<uint32_t>(instance_extensions.size());
  instance_info.ppEnabledExtensionNames = instance_extensions.data();
  if (vkCreateInstance(&instance_info, nullptr, &d->instance) != VK_SUCCESS) {
    return nullptr;
  }
  if (validation) {
    auto create = reinterpret_cast<PFN_vkCreateDebugUtilsMessengerEXT>(
        vkGetInstanceProcAddr(d->instance, "vkCreateDebugUtilsMessengerEXT"));
    VkDebugUtilsMessengerCreateInfoEXT messenger = {
        VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT};
    messenger.messageSeverity =
        VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT |
        VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT;
    messenger.messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT |
                            VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT;
    messenger.pfnUserCallback = OnDebugMessage;
    if (create != nullptr) {
      create(d->instance, &messenger, nullptr, &d->messenger);
    }
  }

  uint32_t count = 0;
  vkEnumeratePhysicalDevices(d->instance, &count, nullptr);
  std::vector<VkPhysicalDevice> devices(count);
  vkEnumeratePhysicalDevices(d->instance, &count, devices.data());
  // A real GPU is preferred over a software one.
  int best_rank = -1;
  for (VkPhysicalDevice candidate : devices) {
    VkPhysicalDeviceProperties properties;
    vkGetPhysicalDeviceProperties(candidate, &properties);
    if (properties.apiVersion < VK_API_VERSION_1_3) continue;
    uint32_t extension_count = 0;
    vkEnumerateDeviceExtensionProperties(candidate, nullptr, &extension_count,
                                         nullptr);
    std::vector<VkExtensionProperties> extensions(extension_count);
    vkEnumerateDeviceExtensionProperties(candidate, nullptr, &extension_count,
                                         extensions.data());
    bool push = false;
    for (const VkExtensionProperties& extension : extensions) {
      if (std::strcmp(extension.extensionName,
                      VK_KHR_PUSH_DESCRIPTOR_EXTENSION_NAME) == 0) {
        push = true;
      }
    }
    // TODO(native-vulkan-descriptor-pool): allocate sets from a pool per
    // frame on a driver with no push descriptors.
    if (!push) continue;
    uint32_t family_count = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &family_count, nullptr);
    std::vector<VkQueueFamilyProperties> families(family_count);
    vkGetPhysicalDeviceQueueFamilyProperties(candidate, &family_count,
                                             families.data());
    int family = -1;
    for (uint32_t i = 0; i < family_count; i++) {
      if (families[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) {
        family = static_cast<int>(i);
        break;
      }
    }
    if (family < 0) continue;
    int rank =
        properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU     ? 3
        : properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 2
        : properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU            ? 0
                                                                          : 1;
    if (rank > best_rank) {
      best_rank = rank;
      d->physical = candidate;
      d->properties = properties;
      d->queue_family = static_cast<uint32_t>(family);
    }
  }
  if (d->physical == VK_NULL_HANDLE) {
    vkDestroyInstance(d->instance, nullptr);
    return nullptr;
  }

  VkPhysicalDeviceFeatures supported = {};
  vkGetPhysicalDeviceFeatures(d->physical, &supported);
  VkPhysicalDeviceFeatures enabled = {};
  enabled.samplerAnisotropy = supported.samplerAnisotropy;
  enabled.fillModeNonSolid = supported.fillModeNonSolid;
  enabled.independentBlend = supported.independentBlend;
  enabled.imageCubeArray = supported.imageCubeArray;
  d->anisotropy = supported.samplerAnisotropy == VK_TRUE;
  d->wireframe = supported.fillModeNonSolid == VK_TRUE;
  VkPhysicalDeviceVulkan13Features features13 = {
      VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
  features13.dynamicRendering = VK_TRUE;
  float priority = 1.0f;
  VkDeviceQueueCreateInfo queue_info = {
      VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
  queue_info.queueFamilyIndex = d->queue_family;
  queue_info.queueCount = 1;
  queue_info.pQueuePriorities = &priority;
  const char* device_extensions[] = {VK_KHR_PUSH_DESCRIPTOR_EXTENSION_NAME};
  VkDeviceCreateInfo device_info = {VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
  device_info.pNext = &features13;
  device_info.queueCreateInfoCount = 1;
  device_info.pQueueCreateInfos = &queue_info;
  device_info.enabledExtensionCount = 1;
  device_info.ppEnabledExtensionNames = device_extensions;
  device_info.pEnabledFeatures = &enabled;
  if (vkCreateDevice(d->physical, &device_info, nullptr, &d->device) !=
      VK_SUCCESS) {
    vkDestroyInstance(d->instance, nullptr);
    return nullptr;
  }
  vkGetDeviceQueue(d->device, d->queue_family, 0, &d->queue);
  d->push_descriptors = reinterpret_cast<PFN_vkCmdPushDescriptorSetKHR>(
      vkGetDeviceProcAddr(d->device, "vkCmdPushDescriptorSetKHR"));
  vkGetPhysicalDeviceMemoryProperties(d->physical, &d->memory);
  VkFormatProperties depth24 = {};
  vkGetPhysicalDeviceFormatProperties(d->physical, VK_FORMAT_D24_UNORM_S8_UINT,
                                      &depth24);
  if (depth24.optimalTilingFeatures &
      VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) {
    d->depth24 = VK_FORMAT_D24_UNORM_S8_UINT;
  }
  VkCommandPoolCreateInfo pool_info = {
      VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
  pool_info.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
  pool_info.queueFamilyIndex = d->queue_family;
  vkCreateCommandPool(d->device, &pool_info, nullptr, &d->pool);
  d->waiter = std::thread(WaiterMain, d.get());
  return d.release();
}

// TODO(native-vulkan-teardown): destroy every live object here. Devices
// last for the life of the process today.
void sn_device_destroy(void* device) {
  Device* d = AsDevice(device);
  {
    std::lock_guard<std::mutex> lock(d->mutex);
    d->stopping = true;
  }
  d->wake.notify_one();
  d->waiter.join();
  vkDeviceWaitIdle(d->device);
  Collect(d);
}

void sn_device_name(void* device, char* out, uint32_t capacity) {
  SetError(out, capacity, AsDevice(device)->properties.deviceName);
}

uint32_t sn_buffer_create(void* device, uint64_t size, void** contents) {
  Device* d = AsDevice(device);
  Collect(d);
  auto buffer = std::make_unique<Buffer>();
  buffer->size = size < 4 ? 4 : size;
  VkBufferCreateInfo info = {VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
  info.size = buffer->size;
  info.usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
               VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
               VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT |
               VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
               VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT |
               VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
               VK_BUFFER_USAGE_TRANSFER_DST_BIT;
  if (vkCreateBuffer(d->device, &info, nullptr, &buffer->buffer) != VK_SUCCESS) {
    return 0;
  }
  VkMemoryRequirements needs;
  vkGetBufferMemoryRequirements(d->device, buffer->buffer, &needs);
  // TODO(native-vulkan-allocator): carve buffers and images out of a few
  // large blocks. A driver caps the number of separate allocations.
  VkMemoryAllocateInfo allocate = {VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  allocate.allocationSize = needs.size;
  if (!FindMemory(d, needs.memoryTypeBits,
                  VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                      VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
                  &allocate.memoryTypeIndex) ||
      vkAllocateMemory(d->device, &allocate, nullptr, &buffer->memory) !=
          VK_SUCCESS) {
    vkDestroyBuffer(d->device, buffer->buffer, nullptr);
    return 0;
  }
  vkBindBufferMemory(d->device, buffer->buffer, buffer->memory, 0);
  vkMapMemory(d->device, buffer->memory, 0, VK_WHOLE_SIZE, 0, &buffer->mapped);
  // A new buffer reads as zeros, as a Metal buffer does.
  std::memset(buffer->mapped, 0, static_cast<size_t>(buffer->size));
  if (contents != nullptr) *contents = buffer->mapped;
  return d->buffers.Add(std::move(buffer));
}

void sn_buffer_release(void* device, uint32_t handle) {
  Device* d = AsDevice(device);
  Collect(d);
  std::shared_ptr<Buffer> buffer = d->buffers.Remove(handle);
  if (buffer == nullptr) return;
  Defer(d, [d, buffer] {
    vkDestroyBuffer(d->device, buffer->buffer, nullptr);
    vkFreeMemory(d->device, buffer->memory, nullptr);
  });
}

// Buffers are mapped memory, so there is nothing to upload.
void sn_buffer_sync(void*, const uint32_t*, uint64_t) {}

uint32_t sn_texture_create(void* device, const uint32_t* words) {
  Device* d = AsDevice(device);
  Collect(d);
  auto texture = std::make_unique<Texture>();
  texture->type = words[0];
  texture->format = FormatOf(d, words[1]);
  texture->alphaOnly = words[1] == 1;
  texture->width = words[2];
  texture->height = words[3];
  texture->mips = words[5] < 1 ? 1 : words[5];
  texture->samples = words[6] < 1 ? 1 : words[6];
  texture->usage = words[7];
  texture->texel = BytesPerTexel(texture->format);
  texture->aspect = AspectOf(texture->format);
  if (texture->format == VK_FORMAT_UNDEFINED || texture->type == 3) return 0;
  uint32_t depth_or_layers = words[4] < 1 ? 1 : words[4];
  bool is_depth = texture->aspect != VK_IMAGE_ASPECT_COLOR_BIT;
  bool target = (texture->usage & SN_USAGE_RENDER_TARGET) != 0;
  bool read = (texture->usage & SN_USAGE_SHADER_READ) != 0;

  VkImageCreateInfo info = {VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
  info.imageType = VK_IMAGE_TYPE_2D;
  info.format = texture->format;
  info.extent = {texture->width, texture->height, 1};
  info.mipLevels = texture->mips;
  info.arrayLayers = 1;
  info.samples = static_cast<VkSampleCountFlagBits>(texture->samples);
  info.tiling = VK_IMAGE_TILING_OPTIMAL;
  info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
  switch (texture->type) {
    case 2:
      info.flags = VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT;
      info.arrayLayers = 6;
      texture->layers = 6;
      break;
    case 4:
      info.arrayLayers = depth_or_layers;
      texture->layers = depth_or_layers;
      break;
    case 5:
      info.imageType = VK_IMAGE_TYPE_3D;
      info.extent.depth = depth_or_layers;
      texture->depth = depth_or_layers;
      // A slice of a volume is drawn into through a 2D view.
      if (target) info.flags = VK_IMAGE_CREATE_2D_ARRAY_COMPATIBLE_BIT;
      break;
    default:
      break;
  }
  info.usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
  if (read) info.usage |= VK_IMAGE_USAGE_SAMPLED_BIT;
  if (target) {
    info.usage |= is_depth ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
                           : VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
  }
  if ((texture->usage & SN_USAGE_SHADER_WRITE) && !is_depth) {
    info.usage |= VK_IMAGE_USAGE_STORAGE_BIT;
  }
  if (vkCreateImage(d->device, &info, nullptr, &texture->image) != VK_SUCCESS) {
    return 0;
  }
  VkMemoryRequirements needs;
  vkGetImageMemoryRequirements(d->device, texture->image, &needs);
  VkMemoryAllocateInfo allocate = {VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
  allocate.allocationSize = needs.size;
  if (!FindMemory(d, needs.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
                  &allocate.memoryTypeIndex) ||
      vkAllocateMemory(d->device, &allocate, nullptr, &texture->memory) !=
          VK_SUCCESS) {
    vkDestroyImage(d->device, texture->image, nullptr);
    return 0;
  }
  vkBindImageMemory(d->device, texture->image, texture->memory, 0);

  if (read) {
    texture->resting = is_depth ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL
                                : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    VkImageViewCreateInfo view = {VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
    view.image = texture->image;
    view.viewType = ViewTypeOf(texture->type);
    view.format = texture->format;
    // A depth texture is sampled for its depth.
    view.subresourceRange.aspectMask =
        (texture->aspect & VK_IMAGE_ASPECT_DEPTH_BIT)
            ? VK_IMAGE_ASPECT_DEPTH_BIT
            : texture->aspect;
    view.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS;
    view.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS;
    if (texture->alphaOnly) {
      view.components = {VK_COMPONENT_SWIZZLE_ZERO, VK_COMPONENT_SWIZZLE_ZERO,
                         VK_COMPONENT_SWIZZLE_ZERO, VK_COMPONENT_SWIZZLE_R};
    }
    if (texture->samples == 1) {
      vkCreateImageView(d->device, &view, nullptr, &texture->sampled);
    }
  } else if (target) {
    texture->resting = is_depth
                           ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL
                           : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
  } else {
    texture->resting = VK_IMAGE_LAYOUT_GENERAL;
  }
  d->uninitialized.push_back(texture.get());
  return d->textures.Add(std::move(texture));
}

void sn_texture_release(void* device, uint32_t handle) {
  Device* d = AsDevice(device);
  Collect(d);
  std::shared_ptr<Texture> texture = d->textures.Remove(handle);
  if (texture == nullptr) return;
  for (auto it = d->uninitialized.begin(); it != d->uninitialized.end(); ++it) {
    if (*it == texture.get()) {
      d->uninitialized.erase(it);
      break;
    }
  }
  Defer(d, [d, texture] { DestroyTexture(d, texture.get()); });
}

int32_t sn_texture_write(void* device,
                         uint32_t handle,
                         uint32_t mip,
                         uint32_t slice,
                         const uint8_t* bytes,
                         uint64_t length) {
  Device* d = AsDevice(device);
  Collect(d);
  Texture* texture = d->textures.Get(handle);
  if (texture == nullptr) return 1;
  if (texture->texel == 0 || texture->samples != 1) return 3;
  uint32_t width = MipSize(texture->width, mip);
  uint32_t height = MipSize(texture->height, mip);
  uint64_t size = static_cast<uint64_t>(width) * height * texture->texel;
  if (length < size) return 4;

  // TODO(native-texture-upload): batch uploads into one pooled staging
  // buffer and one command buffer.
  void* contents = nullptr;
  uint32_t staging = sn_buffer_create(device, size, &contents);
  if (staging == 0) return 5;
  std::memcpy(contents, bytes, static_cast<size_t>(size));
  VkCommandBuffer commands = BeginCommands(d);
  InitializeTextures(d, commands);
  bool volume = texture->type == 5;
  Transition(commands, texture, mip, slice, texture->resting,
             VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
  VkBufferImageCopy region = {};
  region.imageSubresource.aspectMask = texture->aspect;
  region.imageSubresource.mipLevel = mip;
  region.imageSubresource.baseArrayLayer = volume ? 0 : slice;
  region.imageSubresource.layerCount = 1;
  region.imageOffset = {0, 0, volume ? static_cast<int32_t>(slice) : 0};
  region.imageExtent = {width, height, 1};
  vkCmdCopyBufferToImage(commands, d->buffers.Get(staging)->buffer,
                         texture->image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1,
                         &region);
  Transition(commands, texture, mip, slice, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
             texture->resting);
  bool ok = Submit(d, commands, nullptr);
  sn_buffer_release(device, staging);
  return ok ? 0 : 6;
}

int32_t sn_texture_read(void* device,
                        uint32_t handle,
                        uint32_t mip,
                        uint32_t slice,
                        sn_readback_fn callback,
                        uint64_t token) {
  Device* d = AsDevice(device);
  Collect(d);
  Texture* texture = d->textures.Get(handle);
  if (texture == nullptr) return 1;
  if (texture->texel == 0 || texture->samples != 1) return 3;
  uint32_t width = MipSize(texture->width, mip);
  uint32_t height = MipSize(texture->height, mip);
  uint64_t size = static_cast<uint64_t>(width) * height * texture->texel;
  void* contents = nullptr;
  uint32_t staging = sn_buffer_create(device, size, &contents);
  if (staging == 0) return 5;
  VkCommandBuffer commands = BeginCommands(d);
  InitializeTextures(d, commands);
  bool volume = texture->type == 5;
  Transition(commands, texture, mip, slice, texture->resting,
             VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
  VkBufferImageCopy region = {};
  region.imageSubresource.aspectMask = texture->aspect;
  region.imageSubresource.mipLevel = mip;
  region.imageSubresource.baseArrayLayer = volume ? 0 : slice;
  region.imageSubresource.layerCount = 1;
  region.imageOffset = {0, 0, volume ? static_cast<int32_t>(slice) : 0};
  region.imageExtent = {width, height, 1};
  vkCmdCopyImageToBuffer(commands, texture->image,
                         VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                         d->buffers.Get(staging)->buffer, 1, &region);
  Transition(commands, texture, mip, slice, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
             texture->resting);
  bool ok = Submit(d, commands, [callback, token, contents, size](bool done) {
    if (!done) {
      callback(token, nullptr, 0, 1);
      return;
    }
    uint8_t* copy = static_cast<uint8_t*>(std::malloc(static_cast<size_t>(size)));
    std::memcpy(copy, contents, static_cast<size_t>(size));
    callback(token, copy, size, 0);
  });
  // The staging buffer outlives the copy, since its release is deferred
  // past the submit above.
  sn_buffer_release(device, staging);
  return ok ? 0 : 6;
}

uint32_t sn_shader_create(void* device,
                          const uint8_t* source,
                          uint64_t length,
                          // The module names its own stage.
                          uint32_t,
                          const char* entrypoint,
                          char* error,
                          uint32_t error_capacity) {
  Device* d = AsDevice(device);
  Collect(d);
  if (length < 20 || (length & 3) != 0) {
    SetError(error, error_capacity, "The shader is not a SPIR-V module.");
    return 0;
  }
  // The words are copied, since SPIR-V has to be aligned and a bundle's
  // bytes need not be.
  std::vector<uint32_t> words(static_cast<size_t>(length / 4));
  std::memcpy(words.data(), source, static_cast<size_t>(length));
  VkShaderModuleCreateInfo info = {VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
  info.codeSize = static_cast<size_t>(length);
  info.pCode = words.data();
  auto shader = std::make_unique<Shader>();
  if (vkCreateShaderModule(d->device, &info, nullptr, &shader->module) !=
      VK_SUCCESS) {
    SetError(error, error_capacity, "Vulkan refused the shader module.");
    return 0;
  }
  return d->shaders.Add(std::move(shader));
}

void sn_shader_release(void* device, uint32_t handle) {
  Device* d = AsDevice(device);
  Collect(d);
  std::shared_ptr<Shader> shader = d->shaders.Remove(handle);
  if (shader == nullptr) return;
  Defer(d, [d, shader] {
    vkDestroyShaderModule(d->device, shader->module, nullptr);
  });
}

uint32_t sn_render_pipeline_create(void* device,
                                   const uint32_t* words,
                                   char* error,
                                   uint32_t error_capacity) {
  Device* d = AsDevice(device);
  Collect(d);
  const uint32_t* w = words;
  Shader* vertex = d->shaders.Get(*w++);
  Shader* fragment = d->shaders.Get(*w++);
  if (vertex == nullptr || fragment == nullptr) {
    SetError(error, error_capacity, "A pipeline shader was released.");
    return 0;
  }
  uint32_t sample_count = *w++;
  VkFormat depth_format = FormatOf(d, *w++);
  VkFormat stencil_format = FormatOf(d, *w++);
  uint32_t topology_class = *w++;
  uint32_t polygon_mode = *w++;
  // A stencil-only target has no depth plane, and the reverse.
  if (!(AspectOf(depth_format) & VK_IMAGE_ASPECT_DEPTH_BIT)) {
    depth_format = VK_FORMAT_UNDEFINED;
  }
  if (!(AspectOf(stencil_format) & VK_IMAGE_ASPECT_STENCIL_BIT)) {
    stencil_format = VK_FORMAT_UNDEFINED;
  }

  uint32_t color_count = *w++;
  VkFormat color_formats[8] = {};
  VkPipelineColorBlendAttachmentState blends[8] = {};
  for (uint32_t i = 0; i < color_count && i < 8; i++) {
    color_formats[i] = FormatOf(d, *w++);
    blends[i].blendEnable = *w++ != 0;
    blends[i].srcColorBlendFactor = BlendFactorOf(*w++);
    blends[i].dstColorBlendFactor = BlendFactorOf(*w++);
    blends[i].colorBlendOp = BlendOpOf(*w++);
    blends[i].srcAlphaBlendFactor = BlendFactorOf(*w++);
    blends[i].dstAlphaBlendFactor = BlendFactorOf(*w++);
    blends[i].alphaBlendOp = BlendOpOf(*w++);
    blends[i].colorWriteMask =
        VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
        VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
  }

  std::vector<VkVertexInputBindingDescription> buffers(*w++);
  for (VkVertexInputBindingDescription& buffer : buffers) {
    buffer.binding = *w++;
    buffer.stride = *w++;
    buffer.inputRate = *w++ == 1 ? VK_VERTEX_INPUT_RATE_INSTANCE
                                 : VK_VERTEX_INPUT_RATE_VERTEX;
  }
  std::vector<VkVertexInputAttributeDescription> attributes(*w++);
  for (VkVertexInputAttributeDescription& attribute : attributes) {
    attribute.location = *w++;
    attribute.format = VertexFormatOf(*w++);
    attribute.offset = *w++;
    attribute.binding = *w++;
  }

  auto pipeline = std::make_unique<Pipeline>();
  std::vector<VkDescriptorSetLayoutBinding> layout_bindings;
  uint32_t block_count = *w++;
  for (uint32_t i = 0; i < block_count; i++) {
    Binding binding;
    binding.index = *w++;
    uint32_t stage = *w++;
    binding.size = *w++;
    if (binding.index >= kMaxBindings) continue;
    pipeline->bindings.push_back(binding);
    VkDescriptorSetLayoutBinding layout = {};
    layout.binding = binding.index;
    layout.descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
    layout.descriptorCount = 1;
    layout.stageFlags = stage == SN_STAGE_VERTEX ? VK_SHADER_STAGE_VERTEX_BIT
                                                 : VK_SHADER_STAGE_FRAGMENT_BIT;
    layout_bindings.push_back(layout);
  }
  uint32_t texture_count = *w++;
  for (uint32_t i = 0; i < texture_count; i++) {
    Binding binding;
    binding.index = *w++;
    uint32_t stage = *w++;
    w++;  // The texture type, which a layout does not name.
    binding.texture = true;
    if (binding.index >= kMaxBindings) continue;
    pipeline->bindings.push_back(binding);
    VkDescriptorSetLayoutBinding layout = {};
    layout.binding = binding.index;
    layout.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
    layout.descriptorCount = 1;
    layout.stageFlags = stage == SN_STAGE_VERTEX ? VK_SHADER_STAGE_VERTEX_BIT
                                                 : VK_SHADER_STAGE_FRAGMENT_BIT;
    layout_bindings.push_back(layout);
  }

  VkDescriptorSetLayoutCreateInfo set_info = {
      VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
  set_info.flags = VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT_KHR;
  set_info.bindingCount = static_cast<uint32_t>(layout_bindings.size());
  set_info.pBindings = layout_bindings.data();
  vkCreateDescriptorSetLayout(d->device, &set_info, nullptr,
                              &pipeline->set_layout);
  VkPipelineLayoutCreateInfo layout_info = {
      VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
  layout_info.setLayoutCount = 1;
  layout_info.pSetLayouts = &pipeline->set_layout;
  vkCreatePipelineLayout(d->device, &layout_info, nullptr, &pipeline->layout);

  VkPipelineShaderStageCreateInfo stages[2] = {};
  stages[0].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
  stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT;
  stages[0].module = vertex->module;
  stages[0].pName = "main";
  stages[1].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
  stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT;
  stages[1].module = fragment->module;
  stages[1].pName = "main";

  VkPipelineVertexInputStateCreateInfo vertex_input = {
      VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
  vertex_input.vertexBindingDescriptionCount =
      static_cast<uint32_t>(buffers.size());
  vertex_input.pVertexBindingDescriptions = buffers.data();
  vertex_input.vertexAttributeDescriptionCount =
      static_cast<uint32_t>(attributes.size());
  vertex_input.pVertexAttributeDescriptions = attributes.data();

  // The topology is set at each draw, within the class given here.
  VkPipelineInputAssemblyStateCreateInfo assembly = {
      VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
  assembly.topology = topology_class == 1   ? VK_PRIMITIVE_TOPOLOGY_LINE_LIST
                      : topology_class == 2 ? VK_PRIMITIVE_TOPOLOGY_POINT_LIST
                                            : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;

  VkPipelineViewportStateCreateInfo viewport = {
      VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
  viewport.viewportCount = 1;
  viewport.scissorCount = 1;

  VkPipelineRasterizationStateCreateInfo raster = {
      VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
  raster.polygonMode = (polygon_mode == 1 && d->wireframe)
                           ? VK_POLYGON_MODE_LINE
                           : VK_POLYGON_MODE_FILL;
  raster.lineWidth = 1.0f;

  VkPipelineMultisampleStateCreateInfo multisample = {
      VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
  multisample.rasterizationSamples =
      static_cast<VkSampleCountFlagBits>(sample_count < 1 ? 1 : sample_count);

  VkPipelineDepthStencilStateCreateInfo depth_stencil = {
      VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO};

  VkPipelineColorBlendStateCreateInfo blend = {
      VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
  blend.attachmentCount = color_count;
  blend.pAttachments = blends;

  const VkDynamicState dynamic_states[] = {
      VK_DYNAMIC_STATE_VIEWPORT,
      VK_DYNAMIC_STATE_SCISSOR,
      VK_DYNAMIC_STATE_CULL_MODE,
      VK_DYNAMIC_STATE_FRONT_FACE,
      VK_DYNAMIC_STATE_PRIMITIVE_TOPOLOGY,
      VK_DYNAMIC_STATE_DEPTH_TEST_ENABLE,
      VK_DYNAMIC_STATE_DEPTH_WRITE_ENABLE,
      VK_DYNAMIC_STATE_DEPTH_COMPARE_OP,
      VK_DYNAMIC_STATE_STENCIL_TEST_ENABLE,
      VK_DYNAMIC_STATE_STENCIL_OP,
      VK_DYNAMIC_STATE_STENCIL_COMPARE_MASK,
      VK_DYNAMIC_STATE_STENCIL_WRITE_MASK,
      VK_DYNAMIC_STATE_STENCIL_REFERENCE,
  };
  VkPipelineDynamicStateCreateInfo dynamic = {
      VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
  dynamic.dynamicStateCount = sizeof(dynamic_states) / sizeof(dynamic_states[0]);
  dynamic.pDynamicStates = dynamic_states;

  VkPipelineRenderingCreateInfo rendering = {
      VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO};
  rendering.colorAttachmentCount = color_count;
  rendering.pColorAttachmentFormats = color_formats;
  rendering.depthAttachmentFormat = depth_format;
  rendering.stencilAttachmentFormat = stencil_format;

  VkGraphicsPipelineCreateInfo info = {
      VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
  info.pNext = &rendering;
  info.stageCount = 2;
  info.pStages = stages;
  info.pVertexInputState = &vertex_input;
  info.pInputAssemblyState = &assembly;
  info.pViewportState = &viewport;
  info.pRasterizationState = &raster;
  info.pMultisampleState = &multisample;
  info.pDepthStencilState = &depth_stencil;
  info.pColorBlendState = &blend;
  info.pDynamicState = &dynamic;
  info.layout = pipeline->layout;
  // TODO(native-async-pipelines): build on another thread with a pipeline
  // cache on disk, so a first draw does not wait on the compiler.
  VkResult result = vkCreateGraphicsPipelines(d->device, VK_NULL_HANDLE, 1, &info,
                                              nullptr, &pipeline->pipeline);
  if (result != VK_SUCCESS) {
    vkDestroyPipelineLayout(d->device, pipeline->layout, nullptr);
    vkDestroyDescriptorSetLayout(d->device, pipeline->set_layout, nullptr);
    SetError(error, error_capacity,
             "Vulkan refused the pipeline (result " + std::to_string(result) +
                 ").");
    return 0;
  }
  return d->pipelines.Add(std::move(pipeline));
}

void sn_render_pipeline_release(void* device, uint32_t handle) {
  Device* d = AsDevice(device);
  Collect(d);
  std::shared_ptr<Pipeline> pipeline = d->pipelines.Remove(handle);
  if (pipeline == nullptr) return;
  Defer(d, [d, pipeline] {
    vkDestroyPipeline(d->device, pipeline->pipeline, nullptr);
    vkDestroyPipelineLayout(d->device, pipeline->layout, nullptr);
    vkDestroyDescriptorSetLayout(d->device, pipeline->set_layout, nullptr);
  });
}

// TODO(native-window-vulkan): open a window and present to it.
uint32_t sn_window_create(void* device, const char* title, uint32_t width,
                          uint32_t height, char* error,
                          uint32_t error_capacity) {
  (void)device;
  (void)title;
  (void)width;
  (void)height;
  SetError(error, error_capacity, "The Vulkan shim has no window yet.");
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

int32_t sn_submit(void* device,
                  const uint32_t* words,
                  uint64_t count,
                  sn_completion_fn callback,
                  uint64_t token,
                  char* error,
                  uint32_t error_capacity) {
  Device* d = AsDevice(device);
  Collect(d);
  VkCommandBuffer commands = BeginCommands(d);
  if (commands == VK_NULL_HANDLE) {
    SetError(error, error_capacity, "Vulkan has no command buffer to give.");
    return 1;
  }
  InitializeTextures(d, commands);
  auto pass = std::make_unique<PassState>();
  bool open = false;
  Buffer* index_buffer = nullptr;
  std::string failure;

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
        !open) {
      failure = "A pass command was recorded outside a render pass.";
      break;
    }
    switch (opcode) {
      case SN_OP_BEGIN_RENDER_PASS:
        EndRenderPass(commands, pass.get(), &open);
        index_buffer = nullptr;
        failure = BeginRenderPass(d, commands, a, pass.get());
        // A pass that failed part way still has layouts to put back.
        open = failure.empty();
        if (!open) {
          for (const PassState::Returned& entry : pass->returned) {
            Transition(commands, entry.texture, entry.mip, entry.slice,
                       entry.layout, entry.texture->resting);
          }
          pass->returned.clear();
        }
        break;
      case SN_OP_END_PASS:
        EndRenderPass(commands, pass.get(), &open);
        break;
      case SN_OP_SET_PIPELINE: {
        Pipeline* pipeline = d->pipelines.Get(a[0]);
        if (pipeline == nullptr) {
          failure = "A pipeline was released.";
          break;
        }
        vkCmdBindPipeline(commands, VK_PIPELINE_BIND_POINT_GRAPHICS,
                          pipeline->pipeline);
        pass->pipeline = pipeline;
        pass->descriptors_dirty = true;
        break;
      }
      case SN_OP_SET_DEPTH_STENCIL: {
        bool write = a[1] != 0;
        VkCompareOp compare = CompareOf(a[0]);
        // Vulkan writes depth only while the depth test is on.
        bool test = pass->has_depth && (write || compare != VK_COMPARE_OP_ALWAYS);
        vkCmdSetDepthTestEnable(commands, test ? VK_TRUE : VK_FALSE);
        vkCmdSetDepthWriteEnable(commands, write ? VK_TRUE : VK_FALSE);
        vkCmdSetDepthCompareOp(commands, compare);
        vkCmdSetStencilTestEnable(commands, a[2] != 0 ? VK_TRUE : VK_FALSE);
        if (a[2] != 0) {
          const uint32_t* front = a + 3;
          const uint32_t* back = a + 9;
          vkCmdSetStencilOp(commands, VK_STENCIL_FACE_FRONT_BIT,
                            StencilOpOf(front[1]), StencilOpOf(front[3]),
                            StencilOpOf(front[2]), CompareOf(front[0]));
          vkCmdSetStencilOp(commands, VK_STENCIL_FACE_BACK_BIT,
                            StencilOpOf(back[1]), StencilOpOf(back[3]),
                            StencilOpOf(back[2]), CompareOf(back[0]));
          vkCmdSetStencilCompareMask(commands, VK_STENCIL_FACE_FRONT_BIT,
                                     front[4]);
          vkCmdSetStencilCompareMask(commands, VK_STENCIL_FACE_BACK_BIT, back[4]);
          vkCmdSetStencilWriteMask(commands, VK_STENCIL_FACE_FRONT_BIT, front[5]);
          vkCmdSetStencilWriteMask(commands, VK_STENCIL_FACE_BACK_BIT, back[5]);
        }
        break;
      }
      case SN_OP_SET_VERTEX_BUFFER: {
        Buffer* buffer = d->buffers.Get(a[1]);
        if (buffer == nullptr) {
          failure = "A vertex buffer was released.";
          break;
        }
        VkDeviceSize offset = Wide(a + 2);
        vkCmdBindVertexBuffers(commands, a[0], 1, &buffer->buffer, &offset);
        break;
      }
      case SN_OP_SET_INDEX_BUFFER: {
        index_buffer = d->buffers.Get(a[0]);
        if (index_buffer == nullptr) {
          failure = "An index buffer was released.";
          break;
        }
        vkCmdBindIndexBuffer(
            commands, index_buffer->buffer, Wide(a + 1),
            a[3] == 1 ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_UINT16);
        break;
      }
      case SN_OP_SET_UNIFORM: {
        Buffer* buffer = d->buffers.Get(a[2]);
        if (buffer == nullptr) {
          failure = "A uniform buffer was released.";
          break;
        }
        if (a[1] >= kMaxBindings) break;
        VkDescriptorBufferInfo& info = pass->uniforms[a[1]];
        info.buffer = buffer->buffer;
        info.offset = Wide(a + 3);
        VkDeviceSize remaining = buffer->size - info.offset;
        info.range = a[5] == 0 || a[5] > remaining ? remaining : a[5];
        pass->uniform_bound[a[1]] = true;
        pass->descriptors_dirty = true;
        break;
      }
      case SN_OP_SET_TEXTURE: {
        Texture* texture = d->textures.Get(a[2]);
        if (texture == nullptr) {
          failure = "A bound texture was released.";
          break;
        }
        if (texture->sampled == VK_NULL_HANDLE) {
          failure = "A bound texture was not created for sampling.";
          break;
        }
        if (a[1] >= kMaxBindings) break;
        VkDescriptorImageInfo& info = pass->textures[a[1]];
        info.sampler = SamplerFor(d, a[3]);
        info.imageView = texture->sampled;
        info.imageLayout = texture->resting;
        pass->texture_bound[a[1]] = true;
        pass->descriptors_dirty = true;
        break;
      }
      case SN_OP_SET_VIEWPORT:
        SetFlippedViewport(commands, Float(a[0]), Float(a[1]), Float(a[2]),
                           Float(a[3]), Float(a[4]), Float(a[5]));
        break;
      case SN_OP_SET_SCISSOR: {
        VkRect2D scissor = {{static_cast<int32_t>(a[0]),
                             static_cast<int32_t>(a[1])},
                            {a[2], a[3]}};
        vkCmdSetScissor(commands, 0, 1, &scissor);
        break;
      }
      case SN_OP_SET_CULL_MODE:
        vkCmdSetCullMode(commands, a[0] == 1   ? VK_CULL_MODE_FRONT_BIT
                                   : a[0] == 2 ? VK_CULL_MODE_BACK_BIT
                                               : VK_CULL_MODE_NONE);
        break;
      case SN_OP_SET_WINDING:
        vkCmdSetFrontFace(commands, a[0] == 1 ? VK_FRONT_FACE_COUNTER_CLOCKWISE
                                              : VK_FRONT_FACE_CLOCKWISE);
        break;
      case SN_OP_SET_POLYGON_MODE:
        // Baked into the pipeline variant.
        break;
      case SN_OP_SET_STENCIL_REFERENCE:
        vkCmdSetStencilReference(commands, VK_STENCIL_FACE_FRONT_AND_BACK, a[0]);
        break;
      case SN_OP_DRAW:
        failure = PushDescriptors(d, commands, pass.get());
        if (!failure.empty()) break;
        vkCmdSetPrimitiveTopology(commands, TopologyOf(a[0]));
        vkCmdDraw(commands, a[1], a[2], 0, 0);
        break;
      case SN_OP_DRAW_INDEXED:
        if (index_buffer == nullptr) {
          failure = "An indexed draw has no index buffer.";
          break;
        }
        failure = PushDescriptors(d, commands, pass.get());
        if (!failure.empty()) break;
        vkCmdSetPrimitiveTopology(commands, TopologyOf(a[0]));
        vkCmdDrawIndexed(commands, a[1], a[2], 0, 0, 0);
        break;
      case SN_OP_COPY_BUFFER_TO_TEXTURE: {
        EndRenderPass(commands, pass.get(), &open);
        Buffer* buffer = d->buffers.Get(a[0]);
        Texture* texture = d->textures.Get(a[3]);
        if (buffer == nullptr || texture == nullptr || texture->texel == 0) {
          failure = "A buffer to texture copy names a missing resource.";
          break;
        }
        bool volume = texture->type == 5;
        Transition(commands, texture, a[8], a[9], texture->resting,
                   VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
        VkBufferImageCopy region = {};
        region.bufferOffset = Wide(a + 1);
        region.imageSubresource.aspectMask = texture->aspect;
        region.imageSubresource.mipLevel = a[8];
        region.imageSubresource.baseArrayLayer = volume ? 0 : a[9];
        region.imageSubresource.layerCount = 1;
        region.imageOffset = {static_cast<int32_t>(a[4]),
                              static_cast<int32_t>(a[5]),
                              volume ? static_cast<int32_t>(a[9]) : 0};
        region.imageExtent = {a[6], a[7], 1};
        vkCmdCopyBufferToImage(commands, buffer->buffer, texture->image,
                               VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
        Transition(commands, texture, a[8], a[9],
                   VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, texture->resting);
        break;
      }
      default:
        failure = "Unknown opcode " + std::to_string(opcode) + ".";
        break;
    }
    w += length;
  }
  EndRenderPass(commands, pass.get(), &open);
  if (!failure.empty()) {
    // The layout changes recorded so far have to reach the GPU, or the
    // images would no longer be in the layouts this shim believes.
    Submit(d, commands, nullptr);
    SetError(error, error_capacity, failure);
    return 1;
  }
  bool ok = Submit(d, commands, [callback, token](bool done) {
    if (callback != nullptr) callback(token, done ? 0 : 1);
  });
  if (!ok) {
    SetError(error, error_capacity, "Vulkan refused the command buffer.");
    return 1;
  }
  return 0;
}

}  // extern "C"
