# Builds scenec from the library sources build.sh fetches into SCENEC_DEPS.
cmake_minimum_required(VERSION 3.22)
project(scenec C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT DEFINED SCENEC_DEPS)
  message(FATAL_ERROR "Run build.sh, which sets SCENEC_DEPS.")
endif()
if(NOT DEFINED SCENEC_REVISIONS)
  set(SCENEC_REVISIONS "unknown\\n")
endif()
set(D ${SCENEC_DEPS})
if(EMSCRIPTEN)
  include(${CMAKE_CURRENT_SOURCE_DIR}/wasm_module.cmake)
endif()

set(SHADERC_SKIP_TESTS ON CACHE BOOL "" FORCE)
set(SHADERC_SKIP_EXAMPLES ON CACHE BOOL "" FORCE)
set(SHADERC_SKIP_INSTALL ON CACHE BOOL "" FORCE)
set(SHADERC_SKIP_COPYRIGHT_CHECK ON CACHE BOOL "" FORCE)
set(SHADERC_GLSLANG_DIR ${D}/glslang CACHE STRING "" FORCE)
set(SHADERC_SPIRV_TOOLS_DIR ${D}/spirv-tools CACHE STRING "" FORCE)
# Added below, so shaderc must not add it a second time.
set(SHADERC_SPIRV_HEADERS_DIR /nonexistent CACHE STRING "" FORCE)
set(SPIRV_SKIP_EXECUTABLES ON CACHE BOOL "" FORCE)
set(SPIRV_SKIP_TESTS ON CACHE BOOL "" FORCE)
set(SPIRV_WERROR OFF CACHE BOOL "" FORCE)
set(SKIP_SPIRV_TOOLS_INSTALL ON CACHE BOOL "" FORCE)
set(ENABLE_GLSLANG_BINARIES OFF CACHE BOOL "" FORCE)
set(GLSLANG_ENABLE_INSTALL OFF CACHE BOOL "" FORCE)
set(GLSLANG_TESTS OFF CACHE BOOL "" FORCE)
set(ENABLE_PCH OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
# These are added here and not by shaderc, whose own third party rules turn
# glslang's install rules on.
add_subdirectory(${D}/spirv-headers spirv-headers EXCLUDE_FROM_ALL)
add_subdirectory(${D}/spirv-tools spirv-tools EXCLUDE_FROM_ALL)
set(ALLOW_EXTERNAL_SPIRV_TOOLS ON CACHE BOOL "" FORCE)
add_subdirectory(${D}/glslang glslang EXCLUDE_FROM_ALL)
add_subdirectory(${D}/shaderc shaderc EXCLUDE_FROM_ALL)

set(SPIRV_CROSS_CLI OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_TESTS OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_CPP OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_REFLECT OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_C_API OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_ENABLE_UTIL OFF CACHE BOOL "" FORCE)
set(SPIRV_CROSS_SKIP_INSTALL ON CACHE BOOL "" FORCE)
add_subdirectory(${D}/spirv-cross spirv-cross EXCLUDE_FROM_ALL)

add_executable(scenec scenec.cc)
target_compile_definitions(scenec PRIVATE SCENEC_REVISIONS="${SCENEC_REVISIONS}")
target_include_directories(scenec PRIVATE ${D}/spirv-cross)
if(EMSCRIPTEN)
  # The module a page compiles materials with. It is run through its command
  # line over an in-memory file system (packages/scene3d/lib/src/fmat/page/shader_tool_worker.js).
  target_compile_definitions(scenec PRIVATE SCENEC_WEB)
  target_link_libraries(scenec PRIVATE
    shaderc spirv-cross-glsl spirv-cross-core)
  target_link_options(scenec PRIVATE ${SCENE_WASM_LINK_OPTIONS}
    -sEXPORT_NAME=createScenec)
else()
  target_link_libraries(scenec PRIVATE
    shaderc spirv-cross-msl spirv-cross-hlsl spirv-cross-glsl spirv-cross-core)
  find_package(Threads REQUIRED)
  target_link_libraries(scenec PRIVATE Threads::Threads)
endif()
