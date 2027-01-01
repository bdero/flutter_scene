#!/usr/bin/env bash
#
# Compiles the shaders beside this script with a built scenec, for every
# target, and checks what it wrote.
#
#   tools/scenec/test/smoke.sh <scenec> <scratch directory>
set -euo pipefail
BIN="$1"
OUT="$2"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT"
# Paths written into a file reach the tool as they are, so on Windows they
# have to be Windows paths, which a shell there does not use.
native() {
  if command -v cygpath > /dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
printf 'FlatVertex\tvertex\t%s\nFlatFragment\tfragment\t%s\tUNUSED=1\n' \
  "$(native "$HERE/flat.vert")" "$(native "$HERE/flat.frag")" > "$OUT/entries.tsv"
"$BIN" --out="$OUT/flat.scnc" --entries="$OUT/entries.tsv" \
  --targets=gles,vulkan,metal,metal-ios,hlsl
[ "$(head -c 4 "$OUT/flat.scnc")" = "SCNC" ]
# The description is text, so what it should say can be looked for.
grep -aq '"name":"FlatVertex"' "$OUT/flat.scnc"
grep -aq '"name":"FrameInfo"' "$OUT/flat.scnc"
grep -aq '"kind":"2d"' "$OUT/flat.scnc"
grep -aq '_impeller_y_flip' "$OUT/flat.scnc"
# Metal names the entry point after the shader, and HLSL puts the block on
# a register.
grep -aq 'flat_vertex_main' "$OUT/flat.scnc"
grep -aq 'register(b0)' "$OUT/flat.scnc"
# A compute shader says what it reads and writes and how it is dispatched.
printf 'Sum\tcompute\t%s\n' "$(native "$HERE/sum.comp")" > "$OUT/compute.tsv"
"$BIN" --out="$OUT/sum.scnc" --entries="$OUT/compute.tsv" \
  --targets=gles,vulkan,metal,metal-ios
grep -aq '"workgroup":\[8,4,1\]' "$OUT/sum.scnc"
grep -aq '"access":"read"' "$OUT/sum.scnc"
grep -aq '"access":"readWrite"' "$OUT/sum.scnc"
grep -aq '"arrayStride":4' "$OUT/sum.scnc"
# A shader that does not compile fails the run and says why.
printf 'void main() { undeclared = 1.0; }\n' > "$OUT/bad.frag"
printf 'Bad\tfragment\t%s\n' "$(native "$OUT/bad.frag")" > "$OUT/bad.tsv"
if "$BIN" --out="$OUT/bad.scnc" --entries="$OUT/bad.tsv" 2> "$OUT/bad.log"; then
  echo "smoke.sh: a bad shader compiled" >&2
  exit 1
fi
grep -q "undeclared" "$OUT/bad.log"
echo "scenec smoke test passed"
