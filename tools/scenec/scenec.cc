// scenec, the engine's shader compiler.
//
// Compiles GLSL to SPIR-V with shaderc, writes each target asked for, and
// describes what every shader declares, its uniform blocks with their
// members, its textures with their kinds, its storage buffers, and the
// values each stage takes in and puts out.
//
//   scenec --out=<file> --entries=<file> [--include=<dir>]...
//          [--targets=gles,vulkan] [--gles-version=300] [--no-opt]
//          [--jobs=<count>]
//
// The targets are `gles` (GLSL ES text), `vulkan` (SPIR-V), `metal` and
// `metal-ios` (Metal Shading Language for macOS and for every other Apple
// platform) and `hlsl` (HLSL for shader model 5).
//
// The entries file names one shader a line, fields separated by tabs, its
// name, `vertex`, `fragment` or `compute`, its source file, then any macros
// to define for it (`NAME` or `NAME=value`).
//
// The output is one file.
//
//   bytes 0 to 3   "SCNC"
//   u32            the format version, 2
//   u32            the length of the description in bytes
//                  the description, as JSON in UTF-8
//                  the code region
//
// A target's `code` in the description is an offset into the code region
// and a length. Integers are little endian. A resource's `index` is where
// the target's API binds it, the binding number for `gles` and `vulkan`,
// the buffer or texture index for Metal, and the register for `hlsl`.
//
// Version 2 added compute shaders, the Metal and HLSL targets, `index`,
// storage buffers and workgroup sizes. A reader of version 2 reads version
// 1, which has none of them.
//
// The compile options and the conventions of the GLSL ES and Metal targets
// follow the compiler Flutter GPU bundles are built with, so that the same
// source gives the same code from both while the engine uses both.

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <sstream>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

#include "shaderc/shaderc.hpp"
#include "spirv_glsl.hpp"
#include "spirv_parser.hpp"
// The build for a web page writes only what a page draws with.
#ifndef SCENEC_WEB
#include "spirv_hlsl.hpp"
#include "spirv_msl.hpp"
#endif

#ifndef SCENEC_REVISIONS
#define SCENEC_REVISIONS "unknown\n"
#endif

namespace {

constexpr uint32_t kFormatVersion = 2;
// A stage's uniform blocks may not total more than this many bytes, which
// is what the smallest uniform budget among the targets leaves.
constexpr uint32_t kMaxUniformBytes = 6208;

enum class Target { kGles, kVulkan, kMetal, kMetalIos, kHlsl };

enum class Stage { kVertex, kFragment, kCompute };

const char* TargetName(Target target) {
  switch (target) {
    case Target::kGles:
      return "gles";
    case Target::kVulkan:
      return "vulkan";
    case Target::kMetal:
      return "metal";
    case Target::kMetalIos:
      return "metal-ios";
    case Target::kHlsl:
      return "hlsl";
  }
  return "";
}

std::optional<Target> TargetNamed(const std::string& name) {
  for (Target target : {Target::kGles, Target::kVulkan, Target::kMetal,
                        Target::kMetalIos, Target::kHlsl}) {
    if (name == TargetName(target))
      return target;
  }
  return std::nullopt;
}

const char* StageName(Stage stage) {
  switch (stage) {
    case Stage::kVertex:
      return "vertex";
    case Stage::kFragment:
      return "fragment";
    case Stage::kCompute:
      return "compute";
  }
  return "";
}

spv::ExecutionModel ModelOf(Stage stage) {
  switch (stage) {
    case Stage::kVertex:
      return spv::ExecutionModelVertex;
    case Stage::kFragment:
      return spv::ExecutionModelFragment;
    case Stage::kCompute:
      return spv::ExecutionModelGLCompute;
  }
  return spv::ExecutionModelMax;
}

struct Options {
  std::vector<std::string> include_dirs;
  std::string out;
  std::string entries;
  std::vector<Target> targets = {Target::kGles, Target::kVulkan};
  int gles_version = 300;
  bool optimize = true;
  unsigned jobs = 0;
};

struct Entry {
  std::string name;
  Stage stage = Stage::kVertex;
  std::string file;
  std::vector<std::string> defines;
};

// One target of one shader, once compiled.
struct Compiled {
  bool ok = false;
  std::string error;
  std::string entry_point;
  std::string code;
  // The JSON members that describe it, without the enclosing braces.
  std::string description;
};

bool ReadFile(const std::string& path, std::string* out) {
  std::ifstream file(path, std::ios::binary);
  if (!file)
    return false;
  std::stringstream s;
  s << file.rdbuf();
  *out = s.str();
  return true;
}

std::vector<std::string> Split(const std::string& text, char separator) {
  std::vector<std::string> parts;
  std::string part;
  std::istringstream in(text);
  while (std::getline(in, part, separator))
    parts.push_back(part);
  return parts;
}

std::string Quote(std::string_view text) {
  std::string out = "\"";
  for (unsigned char ch : text) {
    switch (ch) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\t':
        out += "\\t";
        break;
      case '\r':
        out += "\\r";
        break;
      default:
        if (ch < 0x20) {
          char escape[8];
          std::snprintf(escape, sizeof(escape), "\\u%04x", ch);
          out += escape;
        } else {
          out.push_back(static_cast<char>(ch));
        }
    }
  }
  out += "\"";
  return out;
}

// Looks in the working directory, then in each include directory in order.
class Includer final : public shaderc::CompileOptions::IncluderInterface {
 public:
  explicit Includer(const std::vector<std::string>* dirs) : dirs_(dirs) {}

  shaderc_include_result* GetInclude(const char* requested,
                                     shaderc_include_type,
                                     const char*,
                                     size_t) override {
    auto* result = new shaderc_include_result();
    static const char kNotFound[] = "Included file not found.";
    result->source_name = "";
    result->source_name_length = 0;
    result->content = kNotFound;
    result->content_length = sizeof(kNotFound) - 1;
    result->user_data = nullptr;
    auto* data = new Data();
    bool found = ReadFile(std::string("./") + requested, &data->content);
    for (size_t i = 0; !found && i < dirs_->size(); i++) {
      found = ReadFile((*dirs_)[i] + "/" + requested, &data->content);
    }
    if (!found) {
      delete data;
      return result;
    }
    data->name = requested;
    result->source_name = data->name.c_str();
    result->source_name_length = data->name.size();
    result->content = data->content.data();
    result->content_length = data->content.size();
    result->user_data = data;
    return result;
  }

  void ReleaseInclude(shaderc_include_result* result) override {
    delete static_cast<Data*>(result->user_data);
    delete result;
  }

 private:
  struct Data {
    std::string name;
    std::string content;
  };
  const std::vector<std::string>* dirs_;
};

void SetLimits(shaderc::CompileOptions* options) {
  using Limit = std::pair<shaderc_limit, int>;
  static const Limit kLimits[] = {
      {shaderc_limit_max_lights, 8},
      {shaderc_limit_max_clip_planes, 6},
      {shaderc_limit_max_texture_units, 2},
      {shaderc_limit_max_texture_coords, 8},
      {shaderc_limit_max_vertex_attribs, 16},
      {shaderc_limit_max_vertex_uniform_components, 4096},
      {shaderc_limit_max_varying_floats, 60},
      {shaderc_limit_max_vertex_texture_image_units, 16},
      {shaderc_limit_max_combined_texture_image_units, 80},
      {shaderc_limit_max_texture_image_units, 16},
      {shaderc_limit_max_fragment_uniform_components, 1024},
      {shaderc_limit_max_draw_buffers, 8},
      {shaderc_limit_max_vertex_uniform_vectors, 256},
      {shaderc_limit_max_varying_vectors, 15},
      {shaderc_limit_max_fragment_uniform_vectors, 256},
      {shaderc_limit_max_vertex_output_vectors, 16},
      {shaderc_limit_max_fragment_input_vectors, 15},
      {shaderc_limit_min_program_texel_offset, -8},
      {shaderc_limit_max_program_texel_offset, 7},
      {shaderc_limit_max_clip_distances, 8},
      {shaderc_limit_max_compute_work_group_count_x, 65535},
      {shaderc_limit_max_compute_work_group_count_y, 65535},
      {shaderc_limit_max_compute_work_group_count_z, 65535},
      {shaderc_limit_max_compute_work_group_size_x, 1024},
      {shaderc_limit_max_compute_work_group_size_y, 1024},
      {shaderc_limit_max_compute_work_group_size_z, 64},
      {shaderc_limit_max_compute_uniform_components, 512},
      {shaderc_limit_max_compute_texture_image_units, 16},
      {shaderc_limit_max_compute_image_uniforms, 8},
      {shaderc_limit_max_compute_atomic_counters, 8},
      {shaderc_limit_max_compute_atomic_counter_buffers, 1},
      {shaderc_limit_max_varying_components, 60},
      {shaderc_limit_max_vertex_output_components, 64},
      {shaderc_limit_max_geometry_input_components, 64},
      {shaderc_limit_max_geometry_output_components, 128},
      {shaderc_limit_max_fragment_input_components, 128},
      {shaderc_limit_max_image_units, 8},
      {shaderc_limit_max_combined_image_units_and_fragment_outputs, 8},
      {shaderc_limit_max_combined_shader_output_resources, 8},
      {shaderc_limit_max_image_samples, 0},
      {shaderc_limit_max_vertex_image_uniforms, 0},
      {shaderc_limit_max_tess_control_image_uniforms, 0},
      {shaderc_limit_max_tess_evaluation_image_uniforms, 0},
      {shaderc_limit_max_geometry_image_uniforms, 0},
      {shaderc_limit_max_fragment_image_uniforms, 8},
      {shaderc_limit_max_combined_image_uniforms, 8},
      {shaderc_limit_max_geometry_texture_image_units, 16},
      {shaderc_limit_max_geometry_output_vertices, 256},
      {shaderc_limit_max_geometry_total_output_components, 1024},
      {shaderc_limit_max_geometry_uniform_components, 512},
      {shaderc_limit_max_geometry_varying_components, 60},
      {shaderc_limit_max_tess_control_input_components, 128},
      {shaderc_limit_max_tess_control_output_components, 128},
      {shaderc_limit_max_tess_control_texture_image_units, 16},
      {shaderc_limit_max_tess_control_uniform_components, 1024},
      {shaderc_limit_max_tess_control_total_output_components, 4096},
      {shaderc_limit_max_tess_evaluation_input_components, 128},
      {shaderc_limit_max_tess_evaluation_output_components, 128},
      {shaderc_limit_max_tess_evaluation_texture_image_units, 16},
      {shaderc_limit_max_tess_evaluation_uniform_components, 1024},
      {shaderc_limit_max_tess_patch_components, 120},
      {shaderc_limit_max_patch_vertices, 32},
      {shaderc_limit_max_tess_gen_level, 64},
      {shaderc_limit_max_viewports, 16},
      {shaderc_limit_max_vertex_atomic_counters, 0},
      {shaderc_limit_max_tess_control_atomic_counters, 0},
      {shaderc_limit_max_tess_evaluation_atomic_counters, 0},
      {shaderc_limit_max_geometry_atomic_counters, 0},
      {shaderc_limit_max_fragment_atomic_counters, 8},
      {shaderc_limit_max_combined_atomic_counters, 8},
      {shaderc_limit_max_atomic_counter_bindings, 1},
      {shaderc_limit_max_vertex_atomic_counter_buffers, 0},
      {shaderc_limit_max_tess_control_atomic_counter_buffers, 0},
      {shaderc_limit_max_tess_evaluation_atomic_counter_buffers, 0},
      {shaderc_limit_max_geometry_atomic_counter_buffers, 0},
      {shaderc_limit_max_fragment_atomic_counter_buffers, 0},
      {shaderc_limit_max_combined_atomic_counter_buffers, 1},
      {shaderc_limit_max_atomic_counter_buffer_size, 32},
      {shaderc_limit_max_transform_feedback_buffers, 4},
      {shaderc_limit_max_transform_feedback_interleaved_components, 64},
      {shaderc_limit_max_cull_distances, 8},
      {shaderc_limit_max_combined_clip_and_cull_distances, 8},
      {shaderc_limit_max_samples, 4},
  };
  for (const auto& [limit, value] : kLimits)
    options->SetLimit(limit, value);
}

shaderc::CompileOptions CompileOptionsFor(const Options& options,
                                          const Entry& entry,
                                          Target target,
                                          bool debug_info) {
  shaderc::CompileOptions o;
  SetLimits(&o);
  // Vertex bindings count from zero and fragment bindings from 64, so the
  // two stages share one set with no collision.
  static const shaderc_uniform_kind kKinds[] = {
      shaderc_uniform_kind_sampler,        shaderc_uniform_kind_texture,
      shaderc_uniform_kind_image,          shaderc_uniform_kind_buffer,
      shaderc_uniform_kind_storage_buffer,
  };
  for (auto kind : kKinds) {
    o.SetBindingBaseForStage(shaderc_fragment_shader, kind, 64);
  }
  o.SetAutoBindUniforms(true);
  o.SetAutoMapLocations(true);
  o.SetPreserveBindings(true);
  o.SetOptimizationLevel(options.optimize
                             ? shaderc_optimization_level_performance
                             : shaderc_optimization_level_zero);
  if (debug_info)
    o.SetGenerateDebugInfo();
  o.SetSourceLanguage(shaderc_source_language_glsl);
  o.SetForcedVersionProfile(460, shaderc_profile_core);
  o.SetTargetEnvironment(shaderc_target_env_vulkan,
                         shaderc_env_version_vulkan_1_1);
  o.SetTargetSpirv(shaderc_spirv_version_1_3);
  // TODO(scenec-defines): define names of our own for the target, and keep
  // these only for the Flutter GPU target once the shaders stop reading
  // them.
  o.AddMacroDefinition("IMPELLER_DEVICE");
  switch (target) {
    case Target::kGles:
      o.AddMacroDefinition("IMPELLER_TARGET_OPENGLES");
      break;
    case Target::kMetal:
      o.AddMacroDefinition("IMPELLER_TARGET_METAL");
      o.AddMacroDefinition("IMPELLER_TARGET_METAL_DESKTOP");
      break;
    case Target::kMetalIos:
      o.AddMacroDefinition("IMPELLER_TARGET_METAL");
      o.AddMacroDefinition("IMPELLER_TARGET_METAL_IOS");
      break;
    case Target::kVulkan:
    // HLSL is written from the module the Vulkan target ships, so a shader
    // takes the same branches for both.
    case Target::kHlsl:
      o.AddMacroDefinition("IMPELLER_TARGET_VULKAN");
      break;
  }
  for (const std::string& define : entry.defines) {
    size_t equals = define.find('=');
    if (equals == std::string::npos) {
      o.AddMacroDefinition(define);
    } else {
      o.AddMacroDefinition(define.substr(0, equals), define.substr(equals + 1));
    }
  }
  o.SetIncluder(std::make_unique<Includer>(&options.include_dirs));
  o.SetVulkanRulesRelaxed(false);
  return o;
}

// A GL vertex shader ends by scaling Y with a uniform, so that a target
// drawn to a texture comes out the same way up as on the other APIs.
std::string InjectYFlip(std::string source) {
  constexpr std::string_view kMainPattern = "\nvoid main(";
  const size_t main_at = source.find(kMainPattern);
  if (main_at == std::string::npos)
    return source;
  source.replace(main_at, kMainPattern.size(), "\nvoid _impeller_user_main(");
  source.append(
      "\nvoid main() {\n  _impeller_user_main();\n  gl_Position.y *= "
      "_impeller_y_flip;\n}\n");
  const std::string declaration = "\nuniform float _impeller_y_flip;\n";
  size_t inject_at = std::string::npos;
  for (size_t at = source.find("\nprecision "); at != std::string::npos;
       at = source.find("\nprecision ", at + 1)) {
    const size_t line_end = source.find('\n', at + 1);
    if (line_end == std::string::npos)
      break;
    inject_at = line_end;
  }
  if (inject_at == std::string::npos) {
    const size_t version_at = source.find("#version");
    if (version_at != std::string::npos) {
      inject_at = source.find('\n', version_at);
    }
  }
  if (inject_at == std::string::npos)
    inject_at = 0;
  source.insert(inject_at, declaration);
  return source;
}

std::string StripUnderscoresAndUpper(std::string_view name) {
  std::string result;
  for (char ch : name) {
    if (ch == '_')
      continue;
    result.push_back(
        static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
  }
  return result;
}

std::string EntryPointName(const std::string& file, Stage stage) {
  size_t slash = file.find_last_of("/\\");
  std::string stem = slash == std::string::npos ? file : file.substr(slash + 1);
  size_t dot = stem.find_last_of('.');
  if (dot != std::string::npos && dot != 0)
    stem = stem.substr(0, dot);
  std::string name;
  if (stem.empty() || !std::isalpha(static_cast<unsigned char>(stem[0]))) {
    name = "i_";
  }
  for (char ch : stem) {
    if (std::isalnum(static_cast<unsigned char>(ch)) || ch == '_') {
      name.push_back(ch);
    }
  }
  return name + "_" + StageName(stage) + "_main";
}

const char* BaseTypeName(spirv_cross::SPIRType::BaseType type) {
  using T = spirv_cross::SPIRType;
  switch (type) {
    case T::Boolean:
      return "bool";
    case T::SByte:
      return "int8";
    case T::UByte:
      return "uint8";
    case T::Short:
      return "int16";
    case T::UShort:
      return "uint16";
    case T::Int:
      return "int";
    case T::UInt:
      return "uint";
    case T::Int64:
      return "int64";
    case T::UInt64:
      return "uint64";
    case T::Half:
      return "half";
    case T::Float:
      return "float";
    case T::Double:
      return "double";
    case T::Struct:
      return "struct";
    default:
      return "other";
  }
}

// A member's name as the source wrote it. The module's own copy is read,
// since writing a target renames any member whose name is a reserved word
// there.
std::string MemberName(const spirv_cross::ParsedIR& ir,
                       const spirv_cross::SPIRType& type,
                       uint32_t index) {
  auto found = ir.meta.find(type.self);
  if (found != ir.meta.end() && index < found->second.members.size() &&
      !found->second.members[index].alias.empty()) {
    return found->second.members[index].alias;
  }
  return "unnamed_" + std::to_string(index);
}

// The members of a struct as a JSON array. Offsets, strides and sizes are
// in bytes, as the shader's layout gives them.
std::string DescribeMembers(const spirv_cross::ParsedIR& ir,
                            const spirv_cross::Compiler& compiler,
                            const spirv_cross::SPIRType& type) {
  std::string out = "[";
  for (uint32_t i = 0; i < type.member_types.size(); i++) {
    const spirv_cross::SPIRType& member =
        compiler.get_type(type.member_types[i]);
    if (i != 0)
      out += ",";
    uint32_t elements = 0;
    if (!member.array.empty()) {
      // A size given by a specialization constant reads as no array.
      elements = member.array_size_literal.front() ? member.array.front() : 0;
    }
    out += "{\"name\":" + Quote(MemberName(ir, type, i));
    out += ",\"type\":" + Quote(BaseTypeName(member.basetype));
    out += ",\"bits\":" + std::to_string(member.width);
    out += ",\"components\":" + std::to_string(member.vecsize);
    out += ",\"columns\":" + std::to_string(member.columns);
    out += ",\"offset\":" +
           std::to_string(compiler.type_struct_member_offset(type, i));
    out += ",\"size\":" +
           std::to_string(compiler.get_declared_struct_member_size(type, i));
    out += ",\"elements\":" + std::to_string(elements);
    if (!member.array.empty()) {
      out += ",\"arrayStride\":" +
             std::to_string(compiler.type_struct_member_array_stride(type, i));
    }
    if (member.columns > 1) {
      out += ",\"matrixStride\":" +
             std::to_string(compiler.type_struct_member_matrix_stride(type, i));
    }
    if (member.basetype == spirv_cross::SPIRType::Struct) {
      out += ",\"struct\":" + Quote(compiler.get_name(member.self));
      out += ",\"members\":" + DescribeMembers(ir, compiler, member);
    }
    out += "}";
  }
  return out + "]";
}

// The values a stage takes in or puts out, as a JSON array.
std::string DescribeInterface(
    const spirv_cross::Compiler& compiler,
    const spirv_cross::SmallVector<spirv_cross::Resource>& resources) {
  std::string out = "[";
  bool first = true;
  for (const auto& resource : resources) {
    const spirv_cross::SPIRType& type = compiler.get_type(resource.type_id);
    if (!first)
      out += ",";
    first = false;
    out += "{\"name\":" + Quote(resource.name);
    out += ",\"location\":" + std::to_string(compiler.get_decoration(
                                  resource.id, spv::DecorationLocation));
    out += ",\"type\":" + Quote(BaseTypeName(type.basetype));
    out += ",\"bits\":" + std::to_string(type.width);
    out += ",\"components\":" + std::to_string(type.vecsize);
    out += ",\"columns\":" + std::to_string(type.columns);
    out += "}";
  }
  return out + "]";
}

const char* TextureKind(const spirv_cross::SPIRType& type) {
  switch (type.image.dim) {
    case spv::DimCube:
      return type.image.arrayed ? "cubeArray" : "cube";
    case spv::Dim3D:
      return "3d";
    case spv::Dim2D:
      return type.image.arrayed ? "2dArray" : "2d";
    default:
      return "other";
  }
}

std::optional<std::vector<uint32_t>> CompileToSpirv(const Options& options,
                                                    const Entry& entry,
                                                    Target target,
                                                    const std::string& source,
                                                    const std::string& name,
                                                    bool debug_info,
                                                    std::string* error) {
  shaderc::Compiler compiler;
  shaderc_shader_kind kind =
      entry.stage == Stage::kVertex     ? shaderc_vertex_shader
      : entry.stage == Stage::kFragment ? shaderc_fragment_shader
                                        : shaderc_compute_shader;
  auto result = compiler.CompileGlslToSpv(
      source.data(), source.size(), kind, entry.name.c_str(), name.c_str(),
      CompileOptionsFor(options, entry, target, debug_info));
  if (result.GetCompilationStatus() != shaderc_compilation_status_success) {
    std::stringstream s;
    s << "GLSL to SPIRV failed; " << result.GetNumErrors() << " error(s) and "
      << result.GetNumWarnings() << " warning(s).\n"
      << result.GetErrorMessage();
    *error = s.str();
    return std::nullopt;
  }
  return std::vector<uint32_t>(result.cbegin(), result.cend());
}

// The sampled images of a module in the order their locations give, the
// ones with no location last in the order met.
std::vector<spirv_cross::ID> ImagesInDeclaredOrder(
    const spirv_cross::ParsedIR& ir,
    const spirv_cross::Compiler& compiler) {
  std::vector<spirv_cross::ID> images;
  ir.for_each_typed_id<spirv_cross::SPIRVariable>(
      [&](uint32_t, const spirv_cross::SPIRVariable& variable) {
        if (variable.storage != spv::StorageClassUniformConstant)
          return;
        if (compiler.get_type(variable.basetype).basetype ==
            spirv_cross::SPIRType::SampledImage) {
          images.push_back(variable.self);
        }
      });
  std::sort(images.begin(), images.end(),
            [&ir](spirv_cross::ID a, spirv_cross::ID b) {
              const auto& flags_a = ir.get_decoration_bitset(a);
              const auto& flags_b = ir.get_decoration_bitset(b);
              if (!flags_a.get(spv::DecorationLocation))
                return false;
              if (!flags_b.get(spv::DecorationLocation))
                return true;
              return ir.get_decoration(a, spv::DecorationLocation) <
                     ir.get_decoration(b, spv::DecorationLocation);
            });
  return images;
}

Compiled CompileTarget(const Options& options,
                       const Entry& entry,
                       const std::string& source,
                       Target target) {
  Compiled out;
  out.entry_point = EntryPointName(entry.file, entry.stage);
  if (target == Target::kHlsl && entry.stage == Stage::kCompute) {
    // TODO(scenec-hlsl-compute): write compute shaders as HLSL, with their
    // storage buffers on registers of their own.
    out.error = "The hlsl target has no compute shaders yet.\n";
    return out;
  }
  // The description is read from a module that keeps its names.
  auto spirv = CompileToSpirv(options, entry, target, source, out.entry_point,
                              true, &out.error);
  if (!spirv)
    return out;

  spirv_cross::Parser parser(spirv->data(), spirv->size());
  parser.parse();
  // Kept apart from the compiler's own copy, which compiling changes.
  const spirv_cross::ParsedIR ir = parser.get_parsed_ir();
  const spv::ExecutionModel model = ModelOf(entry.stage);

  std::unique_ptr<spirv_cross::CompilerGLSL> cross;
#ifndef SCENEC_WEB
  spirv_cross::CompilerMSL* metal = nullptr;
#endif
  // Binding number to register, for HLSL.
  std::map<uint32_t, uint32_t> registers;
  switch (target) {
    case Target::kGles:
    case Target::kVulkan: {
      cross = std::make_unique<spirv_cross::CompilerGLSL>(ir);
      spirv_cross::CompilerGLSL::Options cross_options;
      cross_options.force_zero_initialized_variables = true;
      cross_options.vertex.fixup_clipspace = true;
      if (target == Target::kVulkan) {
        cross_options.vulkan_semantics = true;
      } else {
        cross_options.version = options.gles_version;
        // Compute needs GLSL ES 3.10.
        if (entry.stage == Stage::kCompute && cross_options.version < 310) {
          cross_options.version = 310;
        }
        cross_options.es = true;
      }
      cross->set_common_options(cross_options);
      break;
    }
#ifndef SCENEC_WEB
    case Target::kMetal:
    case Target::kMetalIos: {
      auto compiler = std::make_unique<spirv_cross::CompilerMSL>(ir);
      spirv_cross::CompilerMSL::Options metal_options;
      metal_options.platform = target == Target::kMetalIos
                                   ? spirv_cross::CompilerMSL::Options::iOS
                                   : spirv_cross::CompilerMSL::Options::macOS;
      metal_options.msl_version =
          spirv_cross::CompilerMSL::Options::make_msl_version(1, 2, 0);
      metal_options.use_framebuffer_fetch_subpasses = true;
      compiler->set_msl_options(metal_options);
      // A texture and its sampler share an index, and the indices follow
      // the order the textures were declared in, not the order of use.
      uint32_t index = 0;
      for (spirv_cross::ID image : ImagesInDeclaredOrder(ir, *compiler)) {
        spirv_cross::MSLResourceBinding binding;
        // Compute shaders are left to the automatic numbering.
        binding.stage = entry.stage == Stage::kVertex
                            ? spv::ExecutionModelVertex
                            : spv::ExecutionModelFragment;
        binding.basetype = spirv_cross::SPIRType::SampledImage;
        binding.desc_set =
            compiler->get_decoration(image, spv::DecorationDescriptorSet);
        binding.binding =
            compiler->get_decoration(image, spv::DecorationBinding);
        binding.count = 1;
        binding.msl_texture = index;
        binding.msl_sampler = index;
        compiler->add_msl_resource_binding(binding);
        index++;
      }
      metal = compiler.get();
      cross = std::move(compiler);
      break;
    }
    case Target::kHlsl: {
      auto compiler = std::make_unique<spirv_cross::CompilerHLSL>(ir);
      spirv_cross::CompilerHLSL::Options hlsl_options;
      hlsl_options.shader_model = 50;
      compiler->set_hlsl_options(hlsl_options);
      // Direct3D 11 has 14 constant buffer slots and 16 sampler slots a
      // stage, and the binding numbers run past both, so each kind is
      // numbered from zero in binding order. A texture and its sampler
      // share a number.
      const spirv_cross::ShaderResources declared =
          compiler->get_shader_resources();
      auto assign =
          [&](const spirv_cross::SmallVector<spirv_cross::Resource>& resources,
              bool texture) {
            std::vector<spirv_cross::Resource> ordered(resources.begin(),
                                                       resources.end());
            std::sort(ordered.begin(), ordered.end(),
                      [&](const spirv_cross::Resource& a,
                          const spirv_cross::Resource& b) {
                        return compiler->get_decoration(
                                   a.id, spv::DecorationBinding) <
                               compiler->get_decoration(b.id,
                                                        spv::DecorationBinding);
                      });
            uint32_t next = 0;
            for (const spirv_cross::Resource& resource : ordered) {
              spirv_cross::HLSLResourceBinding binding;
              binding.stage = model;
              binding.desc_set = compiler->get_decoration(
                  resource.id, spv::DecorationDescriptorSet);
              binding.binding =
                  compiler->get_decoration(resource.id, spv::DecorationBinding);
              if (texture) {
                binding.srv.register_binding = next;
                binding.sampler.register_binding = next;
              } else {
                binding.cbv.register_binding = next;
              }
              compiler->add_hlsl_resource_binding(binding);
              registers[binding.binding] = next++;
            }
          };
      assign(declared.uniform_buffers, false);
      assign(declared.sampled_images, true);
      cross = std::move(compiler);
      break;
    }
#else
    default:
      out.error = std::string("This build has no ") + TargetName(target) +
                  " target.\n";
      return out;
#endif
  }
  // Metal and Vulkan name the entry point after the shader, so several
  // shaders can share a library. The others need it to be main.
  if (target == Target::kMetal || target == Target::kMetalIos ||
      target == Target::kVulkan) {
    cross->rename_entry_point("main", out.entry_point, model);
  }

  if (target == Target::kGles) {
    // A GL program finds a block's members by the block's instance name, so
    // a block whose instance is not named after it is given that name.
    for (const auto& block : cross->get_shader_resources().uniform_buffers) {
      const std::string block_name = cross->get_name(block.base_type_id);
      const std::string instance_name = cross->get_name(block.id);
      if (StripUnderscoresAndUpper(instance_name) ==
          StripUnderscoresAndUpper(block_name)) {
        continue;
      }
      cross->set_name(block.id, "_" + block_name);
    }
  }
  uint32_t uniform_bytes = 0;
  for (const auto& block : cross->get_shader_resources().uniform_buffers) {
    uniform_bytes += static_cast<uint32_t>(
        cross->get_declared_struct_size(cross->get_type(block.base_type_id)));
  }
  if (uniform_bytes > kMaxUniformBytes) {
    out.error = "Uniform buffer size exceeds max (" +
                std::to_string(kMaxUniformBytes) +
                "): " + std::to_string(uniform_bytes) + "\n";
    return out;
  }

  // Every target is written, the Vulkan one included, since a resource's
  // index and name are only settled once it has been.
  std::string text;
  try {
    text = cross->compile();
  } catch (const std::exception& error) {
    out.error = std::string("SPIR-V to ") + TargetName(target) + " failed; " +
                error.what() + "\n";
    return out;
  }
  if (target == Target::kVulkan) {
    // The module shipped carries no debug information.
    auto stripped = CompileToSpirv(options, entry, target, source,
                                   out.entry_point, false, &out.error);
    if (!stripped)
      return out;
    out.code.assign(reinterpret_cast<const char*>(stripped->data()),
                    stripped->size() * sizeof(uint32_t));
  } else {
    out.code = std::move(text);
    if (target == Target::kGles && entry.stage == Stage::kVertex) {
      out.code = InjectYFlip(std::move(out.code));
    }
  }

  const spirv_cross::ShaderResources resources = cross->get_shader_resources();
  // Where the target's API binds a resource.
  auto index_of = [&](spirv_cross::ID id) -> uint32_t {
#ifndef SCENEC_WEB
    if (metal != nullptr)
      return metal->get_automatic_msl_resource_binding(id);
#endif
    uint32_t binding = cross->get_decoration(id, spv::DecorationBinding);
    if (target == Target::kHlsl) {
      auto found = registers.find(binding);
      return found == registers.end() ? binding : found->second;
    }
    return binding;
  };
  auto place = [&](spirv_cross::ID id) {
    return ",\"set\":" +
           std::to_string(
               cross->get_decoration(id, spv::DecorationDescriptorSet)) +
           ",\"binding\":" +
           std::to_string(cross->get_decoration(id, spv::DecorationBinding)) +
           ",\"index\":" + std::to_string(index_of(id));
  };

  std::string& d = out.description;
  d += "\"entry\":" + Quote(out.entry_point);
  d += ",\"blocks\":[";
  bool first = true;
  for (const auto& block : resources.uniform_buffers) {
    const spirv_cross::SPIRType& type = cross->get_type(block.base_type_id);
    if (!first)
      d += ",";
    first = false;
    d += "{\"name\":" + Quote(block.name);
    d += ",\"instance\":" + Quote(cross->get_name(block.id));
    d += place(block.id);
    d += ",\"size\":" + std::to_string(cross->get_declared_struct_size(type));
    d += ",\"members\":" + DescribeMembers(ir, *cross, type);
    d += "}";
  }
  d += "],\"textures\":[";
  first = true;
  for (const auto& image : resources.sampled_images) {
    const spirv_cross::SPIRType& type = cross->get_type(image.type_id);
    if (!first)
      d += ",";
    first = false;
    d += "{\"name\":" + Quote(image.name);
    d += place(image.id);
    d += ",\"kind\":" + Quote(TextureKind(type));
    d += ",\"sampled\":" +
         Quote(BaseTypeName(cross->get_type(type.image.type).basetype));
    d += std::string(",\"depth\":") + (type.image.depth ? "true" : "false");
    d += std::string(",\"multisampled\":") + (type.image.ms ? "true" : "false");
    d += "}";
  }
  d += "],\"storageBuffers\":[";
  first = true;
  for (const auto& buffer : resources.storage_buffers) {
    const spirv_cross::SPIRType& type = cross->get_type(buffer.base_type_id);
    // The qualifiers may sit on the block or on every member of it.
    const auto flags = cross->get_buffer_block_flags(buffer.id);
    const bool no_write = flags.get(spv::DecorationNonWritable);
    const bool no_read = flags.get(spv::DecorationNonReadable);
    const size_t fixed = cross->get_declared_struct_size_runtime_array(type, 0);
    if (!first)
      d += ",";
    first = false;
    d += "{\"name\":" + Quote(buffer.name);
    d += place(buffer.id);
    d += std::string(",\"access\":") + (no_write && !no_read ? "\"read\""
                                        : no_read && !no_write
                                            ? "\"write\""
                                            : "\"readWrite\"");
    // The bytes before the trailing array, and the bytes each of its
    // elements adds.
    d += ",\"size\":" + std::to_string(fixed);
    d += ",\"arrayStride\":" +
         std::to_string(cross->get_declared_struct_size_runtime_array(type, 1) -
                        fixed);
    d += "}";
  }
  d += "],\"inputs\":" + DescribeInterface(*cross, resources.stage_inputs);
  d += ",\"outputs\":" + DescribeInterface(*cross, resources.stage_outputs);
  if (entry.stage == Stage::kCompute) {
    // A size driven by a specialization constant reads as zero, which a
    // runtime that must know the size up front cannot use.
    spirv_cross::SpecializationConstant x, y, z;
    cross->get_work_group_size_specialization_constants(x, y, z);
    const spirv_cross::SpecializationConstant* specs[3] = {&x, &y, &z};
    d += ",\"workgroup\":[";
    for (uint32_t axis = 0; axis < 3; axis++) {
      const uint32_t size = specs[axis]->id != 0
                                ? 0
                                : cross->get_execution_mode_argument(
                                      spv::ExecutionModeLocalSize, axis);
      if (size == 0) {
        out.error =
            "A compute shader must size its workgroup with a literal "
            "local_size, not a specialization constant.\n";
        return out;
      }
      d += (axis == 0 ? "" : ",") + std::to_string(size);
    }
    d += "]";
  }
  out.ok = true;
  return out;
}

void PutU32(std::string* out, uint32_t value) {
  for (int shift = 0; shift < 32; shift += 8) {
    out->push_back(static_cast<char>((value >> shift) & 0xFF));
  }
}

int Usage() {
  std::cerr << "usage: scenec --out=<file> --entries=<file> "
               "[--include=<dir>]... "
               "[--targets=gles,vulkan,metal,metal-ios,hlsl] "
               "[--gles-version=300] [--no-opt] [--jobs=<count>]\n";
  return 2;
}

}  // namespace

int main(int argc, char** argv) {
  Options options;
  for (int i = 1; i < argc; i++) {
    const std::string arg = argv[i];
    auto value = [&arg](const char* flag) -> std::optional<std::string> {
      const size_t length = std::strlen(flag);
      if (arg.compare(0, length, flag) != 0)
        return std::nullopt;
      return arg.substr(length);
    };
    if (arg == "--version") {
      std::cout << "scenec format " << kFormatVersion << "\n"
                << SCENEC_REVISIONS;
      return 0;
    } else if (auto out = value("--out=")) {
      options.out = *out;
    } else if (auto entries = value("--entries=")) {
      options.entries = *entries;
    } else if (auto dir = value("--include=")) {
      options.include_dirs.push_back(*dir);
    } else if (auto version = value("--gles-version=")) {
      options.gles_version = std::atoi(version->c_str());
    } else if (auto jobs = value("--jobs=")) {
      options.jobs = static_cast<unsigned>(std::atoi(jobs->c_str()));
    } else if (arg == "--no-opt") {
      options.optimize = false;
    } else if (auto targets = value("--targets=")) {
      options.targets.clear();
      for (const std::string& name : Split(*targets, ',')) {
        std::optional<Target> target = TargetNamed(name);
        if (!target) {
          // TODO(scenec-targets): WGSL.
          std::cerr << "scenec: unknown target " << name << "\n";
          return 2;
        }
        options.targets.push_back(*target);
      }
    } else {
      std::cerr << "scenec: unknown option " << arg << "\n";
      return Usage();
    }
  }
  if (options.out.empty() || options.entries.empty() ||
      options.targets.empty()) {
    return Usage();
  }

  std::string listing;
  if (!ReadFile(options.entries, &listing)) {
    std::cerr << "scenec: cannot read " << options.entries << "\n";
    return 2;
  }
  std::vector<Entry> entries;
  for (std::string line : Split(listing, '\n')) {
    if (!line.empty() && line.back() == '\r')
      line.pop_back();
    if (line.empty())
      continue;
    const std::vector<std::string> fields = Split(line, '\t');
    std::optional<Stage> stage;
    if (fields.size() >= 3) {
      for (Stage candidate :
           {Stage::kVertex, Stage::kFragment, Stage::kCompute}) {
        if (fields[1] == StageName(candidate))
          stage = candidate;
      }
    }
    if (!stage) {
      std::cerr << "scenec: an entry needs a name, vertex, fragment or "
                   "compute, and a file: "
                << line << "\n";
      return 2;
    }
    Entry entry;
    entry.name = fields[0];
    entry.stage = *stage;
    entry.file = fields[2];
    entry.defines.assign(fields.begin() + 3, fields.end());
    entries.push_back(std::move(entry));
  }

  // One job is one target of one shader. Each worker takes the next.
  const size_t target_count = options.targets.size();
  std::vector<Compiled> compiled(entries.size() * target_count);
  std::vector<std::string> sources(entries.size());
  for (size_t i = 0; i < entries.size(); i++) {
    if (!ReadFile(entries[i].file, &sources[i])) {
      std::cerr << "Could not open file for shader \"" << entries[i].name
                << "\".\n";
      return 1;
    }
  }
  std::atomic<size_t> next{0};
  unsigned jobs =
      options.jobs != 0 ? options.jobs : std::thread::hardware_concurrency();
#ifdef SCENEC_WEB
  // The page runs it in one worker, with no shared memory to thread over.
  jobs = 1;
#endif
  if (jobs == 0)
    jobs = 1;
  auto work = [&] {
    for (;;) {
      const size_t job = next.fetch_add(1);
      if (job >= compiled.size())
        return;
      const size_t entry = job / target_count;
      compiled[job] = CompileTarget(options, entries[entry], sources[entry],
                                    options.targets[job % target_count]);
    }
  };
  std::vector<std::thread> workers;
  for (unsigned i = 1; i < jobs && i < compiled.size(); i++) {
    workers.emplace_back(work);
  }
  work();
  for (std::thread& worker : workers)
    worker.join();

  // Every failure is reported, in entry order, before giving up.
  bool failed = false;
  for (size_t job = 0; job < compiled.size(); job++) {
    if (compiled[job].ok)
      continue;
    failed = true;
    std::cerr << compiled[job].error << "\nCompilation failed for shader \""
              << entries[job / target_count].name << "\" ("
              << TargetName(options.targets[job % target_count]) << ").\n";
  }
  if (failed)
    return 1;

  std::string description = "{\"format\":" + std::to_string(kFormatVersion);
  description += ",\"revisions\":" + Quote(SCENEC_REVISIONS);
  description += ",\"shaders\":[";
  std::string code;
  for (size_t i = 0; i < entries.size(); i++) {
    if (i != 0)
      description += ",";
    description += "{\"name\":" + Quote(entries[i].name);
    description +=
        std::string(",\"stage\":") + Quote(StageName(entries[i].stage));
    description += ",\"targets\":{";
    for (size_t t = 0; t < target_count; t++) {
      const Compiled& target = compiled[i * target_count + t];
      if (t != 0)
        description += ",";
      description += Quote(TargetName(options.targets[t])) + ":{";
      description += "\"code\":[" + std::to_string(code.size()) + "," +
                     std::to_string(target.code.size()) + "],";
      description += target.description + "}";
      code += target.code;
    }
    description += "}}";
  }
  description += "]}";

  std::string file = "SCNC";
  PutU32(&file, kFormatVersion);
  PutU32(&file, static_cast<uint32_t>(description.size()));
  file += description;
  file += code;
  std::ofstream out(options.out, std::ios::binary | std::ios::trunc);
  if (!out) {
    std::cerr << "scenec: cannot write " << options.out << "\n";
    return 1;
  }
  out.write(file.data(), static_cast<std::streamsize>(file.size()));
  return 0;
}
