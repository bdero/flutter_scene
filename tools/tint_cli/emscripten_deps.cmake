# Adds SPIRV-Headers and SPIRV-Tools to a WebAssembly build of Dawn.
#
# Dawn leaves them out under Emscripten, where it expects no SPIR-V, and
# Tint's SPIR-V reader needs them. build.sh passes this file as
# CMAKE_PROJECT_Dawn_INCLUDE, which runs right after Dawn's project() and
# before it reaches its own dependencies.

if(NOT EMSCRIPTEN)
  return()
endif()

set(_third_party "${Dawn_SOURCE_DIR}/third_party")

if(NOT TARGET SPIRV-Headers)
  set(SPIRV_HEADERS_SKIP_EXAMPLES ON CACHE BOOL "" FORCE)
  set(SPIRV_HEADERS_SKIP_INSTALL ON CACHE BOOL "" FORCE)
  add_subdirectory("${_third_party}/spirv-headers/src"
                   "${CMAKE_BINARY_DIR}/third_party/spirv-headers")
endif()

if(NOT TARGET SPIRV-Tools)
  set(ENABLE_RTTI ON CACHE BOOL "" FORCE)
  set(SPIRV_SKIP_TESTS ON CACHE BOOL "" FORCE)
  set(SPIRV_SKIP_EXECUTABLES ON CACHE BOOL "" FORCE)
  set(SKIP_SPIRV_TOOLS_INSTALL ON CACHE BOOL "" FORCE)
  set(SPIRV_WERROR OFF CACHE BOOL "" FORCE)
  # Must land at ${CMAKE_BINARY_DIR}/third_party/spirv-tools, since that is
  # where the generated core_tables_*.inc are looked up from.
  add_subdirectory("${_third_party}/spirv-tools/src"
                   "${CMAKE_BINARY_DIR}/third_party/spirv-tools" EXCLUDE_FROM_ALL)
endif()
