#!/usr/bin/env bash
#
# Builds flutter_scene_tint, the native SPIR-V to WGSL translator the build
# hook downloads, for the host it runs on.
#
#   DAWN_SRC=/path/to/dawn ./build.sh [--web] [outDir]
#
# With --web it builds the WebAssembly module a page compiles materials with,
# flutter_scene_tint.js and flutter_scene_tint.wasm, which needs an activated
# Emscripten SDK.
#
# Requires cmake, ninja, and a C++20 compiler (MSVC on Windows, from a
# developer shell). Dawn must be checked out at DAWN_REVISION below; its
# third-party dependencies are fetched by the configure step. Extra CMake
# arguments come from CMAKE_EXTRA_ARGS (the macOS release passes a universal
# CMAKE_OSX_ARCHITECTURES).
#
# Google's prebuilt tint ships with the SPIR-V reader off, which is why we
# build our own.
set -euo pipefail

# The Dawn commit every published flutter_scene_tint is cut from.
DAWN_REVISION=cd2d5a667d1140af6e89f4c4c24f6545e1d5d2d7

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WEB=""
if [ "${1:-}" = "--web" ]; then
  WEB=1
  shift
  command -v emcmake >/dev/null || {
    echo "build.sh: --web needs an activated Emscripten SDK" >&2
    exit 2
  }
fi
OUT="${1:-$HERE/out${WEB:+_web}}"
DAWN_SRC="${DAWN_SRC:-}"
[ -n "$DAWN_SRC" ] || { echo "build.sh: set DAWN_SRC to a Dawn checkout" >&2; exit 2; }

REV="$(git -C "$DAWN_SRC" rev-parse HEAD 2>/dev/null || echo unknown)"
if [ "$REV" != "$DAWN_REVISION" ]; then
  echo "build.sh: Dawn is at $REV, expected $DAWN_REVISION" >&2
  exit 2
fi

WRAPPER_DIR="$DAWN_SRC/flutter_scene_tint_wrapper"
mkdir -p "$WRAPPER_DIR"
cp "$HERE/flutter_scene_tint.cpp" "$HERE/CMakeLists.txt" \
  "$HERE/../scenec/wasm_module.cmake" "$WRAPPER_DIR/"
if ! grep -q "add_subdirectory(flutter_scene_tint_wrapper)" "$DAWN_SRC/CMakeLists.txt"; then
  printf '\n# Added by flutter_scene tools/tint_cli/build.sh\nadd_subdirectory(flutter_scene_tint_wrapper)\n' \
    >> "$DAWN_SRC/CMakeLists.txt"
fi

# A static C++ runtime on Linux, so the binary runs on distributions older
# than the build machine.
HOST_ARGS=()
if [ "$(uname -s)" = "Linux" ]; then
  HOST_ARGS+=("-DCMAKE_EXE_LINKER_FLAGS=-static-libstdc++ -static-libgcc")
fi

if [ -n "$WEB" ]; then
  # emscripten_deps.cmake reads these before Dawn's own configure fetches them.
  python3 "$DAWN_SRC/tools/fetch_dawn_dependencies.py" --directory "$DAWN_SRC"
  HOST_ARGS=(
    "-DCMAKE_PROJECT_Dawn_INCLUDE=$HERE/emscripten_deps.cmake"
    # A page downloads it, so it is built for size.
    "-DCMAKE_BUILD_TYPE=MinSizeRel"
    "-DCMAKE_CXX_FLAGS_MINSIZEREL=-Oz -DNDEBUG"
  )
fi

# shellcheck disable=SC2086
${WEB:+emcmake} cmake -S "$DAWN_SRC" -B "$OUT" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  ${HOST_ARGS[@]+"${HOST_ARGS[@]}"} \
  -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
  -DFLUTTER_SCENE_TINT_REVISION="$REV" \
  -DDAWN_FETCH_DEPENDENCIES=ON \
  -DDAWN_BUILD_SAMPLES=OFF \
  -DDAWN_BUILD_TESTS=OFF \
  -DDAWN_BUILD_BENCHMARKS=OFF \
  -DDAWN_BUILD_PROTOBUF=OFF \
  -DTINT_BUILD_TESTS=OFF \
  -DTINT_BUILD_BENCHMARKS=OFF \
  -DTINT_BUILD_CMD_TOOLS=OFF \
  -DTINT_BUILD_IR_BINARY=OFF \
  -DTINT_BUILD_SPV_READER=ON \
  -DTINT_BUILD_WGSL_WRITER=ON \
  -DTINT_BUILD_SPV_WRITER=OFF \
  -DTINT_BUILD_WGSL_READER=OFF \
  -DTINT_BUILD_GLSL_WRITER=OFF \
  -DTINT_BUILD_GLSL_VALIDATOR=OFF \
  -DTINT_BUILD_HLSL_WRITER=OFF \
  -DTINT_BUILD_MSL_WRITER=OFF \
  -DDAWN_ENABLE_D3D11=OFF \
  -DDAWN_ENABLE_D3D12=OFF \
  -DDAWN_ENABLE_METAL=OFF \
  -DDAWN_ENABLE_NULL=OFF \
  -DDAWN_ENABLE_DESKTOP_GL=OFF \
  -DDAWN_ENABLE_OPENGLES=OFF \
  -DDAWN_ENABLE_VULKAN=OFF \
  -DDAWN_USE_GLFW=OFF \
  -DDAWN_USE_X11=OFF \
  -DDAWN_USE_WAYLAND=OFF \
  -DDAWN_SUPPORTS_CXX_MODULES=OFF \
  ${CMAKE_EXTRA_ARGS:-}

cmake --build "$OUT" --target flutter_scene_tint

if [ -n "$WEB" ]; then
  # A page serves the module, so the licenses of what is in it go along.
  for dir in . third_party/abseil-cpp third_party/spirv-headers/src \
    third_party/spirv-tools/src; do
    printf '==== %s ====\n\n' "$([ "$dir" = . ] && echo dawn || echo "$dir")"
    find "$DAWN_SRC/$dir" -maxdepth 1 -type f -name 'LICENSE*' -exec cat {} +
    printf '\n'
  done > "$OUT/flutter_scene_tint.LICENSES.txt"
  find "$OUT" -name 'flutter_scene_tint.js' -o -name 'flutter_scene_tint.wasm' | xargs ls -la
  exit 0
fi

BIN="$OUT/flutter_scene_tint"
[ -f "$BIN.exe" ] && BIN="$BIN.exe"
"$BIN" --version
ls -la "$BIN"
