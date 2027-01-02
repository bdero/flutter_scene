#!/usr/bin/env bash
#
# Builds scenec, the engine's shader compiler, for the host it runs on.
#
#   ./build.sh [--web] [outDir]
#
# With --web it builds the WebAssembly module a page compiles materials with,
# scenec.js and scenec.wasm, which needs an activated Emscripten SDK.
#
# Requires git, cmake, ninja and a C++17 compiler (MSVC on Windows, from a
# developer shell). The libraries it is built from are fetched at the
# revisions below into SCENEC_DEPS, which defaults to a directory beside the
# output. Extra CMake arguments come from CMAKE_EXTRA_ARGS (the macOS release
# passes a universal CMAKE_OSX_ARCHITECTURES).
set -euo pipefail

# Each line is a directory, a repository and the commit built from. These
# are the upstream commits under the toolchain of the engine release the
# pinned impellerc comes from, so the two compilers can be compared byte for
# byte. Bump them together with that pin. A file under patches/ named for a
# directory is applied to it.
DEPS="
glslang       https://github.com/KhronosGroup/glslang.git       ce138e2c2d6992b31ff4cd2e955904637785a881
shaderc       https://github.com/google/shaderc.git             0c40fcc31d5cf56fba33bff0b1d469c344139cd8
spirv-headers https://github.com/KhronosGroup/SPIRV-Headers.git c63848ecf2200425511319fd8bf2c17b751e501e
spirv-tools   https://github.com/KhronosGroup/SPIRV-Tools.git   58fe144fdc8847b303be51d4f8fcc9e7da17056e
spirv-cross   https://github.com/KhronosGroup/SPIRV-Cross.git   b8fcf307f1f347089e3c46eb4451d27f32ebc8d3
"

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
SCENEC_DEPS="${SCENEC_DEPS:-$OUT/deps}"
mkdir -p "$SCENEC_DEPS"

REVISIONS=""
while read -r name url commit; do
  [ -n "$name" ] || continue
  dir="$SCENEC_DEPS/$name"
  if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" != "$commit" ]; then
    rm -rf "$dir"
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
    git -C "$dir" fetch -q --depth 1 origin "$commit"
    git -C "$dir" checkout -q FETCH_HEAD
  fi
  # The commit is the pin. A checkout that is not it fails the build.
  [ "$(git -C "$dir" rev-parse HEAD)" = "$commit" ] || {
    echo "build.sh: $name is not at $commit" >&2
    exit 2
  }
  # A library with a patch beside this script is built with it applied.
  patch="$HERE/patches/$name.patch"
  if [ -f "$patch" ] && git -C "$dir" apply --check "$patch" 2>/dev/null; then
    git -C "$dir" apply "$patch"
  fi
  if [ -f "$patch" ]; then
    git -C "$dir" apply --reverse --check "$patch" || {
      echo "build.sh: $patch does not apply to $name" >&2
      exit 2
    }
    REVISIONS="$REVISIONS$name ${commit:0:12} patched\\n"
  else
    REVISIONS="$REVISIONS$name ${commit:0:12}\\n"
  fi
done <<< "$DEPS"

# A static C++ runtime on Linux, so the binary runs on distributions older
# than the build machine.
HOST_ARGS=()
if [ "$(uname -s)" = "Linux" ]; then
  HOST_ARGS+=("-DCMAKE_EXE_LINKER_FLAGS=-static-libstdc++ -static-libgcc")
fi

# shellcheck disable=SC2086
${WEB:+emcmake} cmake -S "$HERE" -B "$OUT/build" -G Ninja \
  ${HOST_ARGS[@]+"${HOST_ARGS[@]}"} \
  -DCMAKE_BUILD_TYPE=Release \
  -DSCENEC_DEPS="$SCENEC_DEPS" \
  -DSCENEC_REVISIONS="$REVISIONS" \
  ${CMAKE_EXTRA_ARGS:-}

cmake --build "$OUT/build" --target scenec

if [ -n "$WEB" ]; then
  # A page serves the module, so the licenses of what is in it go along.
  for name in glslang shaderc spirv-headers spirv-tools spirv-cross; do
    printf '==== %s ====\n\n' "$name"
    find "$SCENEC_DEPS/$name" -maxdepth 1 -type f -name 'LICENSE*' -exec cat {} +
    printf '\n'
  done > "$OUT/build/scenec.LICENSES.txt"
  ls -la "$OUT/build/scenec.js" "$OUT/build/scenec.wasm"
  exit 0
fi

BIN="$OUT/build/scenec"
[ -f "$BIN.exe" ] && BIN="$BIN.exe"
"$BIN" --version
ls -la "$BIN"
