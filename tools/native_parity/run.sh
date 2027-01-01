#!/usr/bin/env bash
# Renders the shared parity scenes through scene_native and through Flutter
# GPU on this Mac, then compares the two sets of frames.
#
#   tools/native_parity/run.sh
#
# Frames and diffs land under build/native_parity/. The Flutter side is a
# debug macOS app started in the background, which exits when it is done.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
root="$PWD"
out="$root/build/native_parity"
rm -rf "$out"
mkdir -p "$out/raw_native" "$out/raw_flutter_gpu"

(
  cd packages/scene_native
  dart run scene3d:build --target macos --output build/scene_assets
  dart run tool/parity_capture.dart "$out/raw_native"
)

(
  cd examples/stress_bench
  flutter build macos --debug -t lib/parity_capture.dart
  open -g -W -n --stdout "$out/flutter_gpu.log" --stderr "$out/flutter_gpu.err" \
    build/macos/Build/Products/Debug/stress_bench.app
)
grep -q PARITY_DONE "$out/flutter_gpu.log" || {
  cat "$out/flutter_gpu.err" >&2
  exit 1
}
frames="$(grep -m1 PARITY_OUT "$out/flutter_gpu.log" | cut -d' ' -f2-)"
cp "$frames"/*.rgba "$out/raw_flutter_gpu/"

python3 tools/native_parity/rgba_to_png.py "$out/raw_native" "$out/native" 640 360
python3 tools/native_parity/rgba_to_png.py "$out/raw_flutter_gpu" "$out/flutter_gpu" 640 360
python3 tools/webgpu_smoke/compare_frames.py --diff-dir "$out/diff" \
  "$out/flutter_gpu" "$out/native"
