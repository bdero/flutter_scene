#!/usr/bin/env bash
#
# Compiles the two shaders beside this script with a built scenec and checks
# what it wrote.
#
#   tools/scenec/test/smoke.sh <scenec> <scratch directory>
set -euo pipefail
BIN="$1"
OUT="$2"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$OUT"
printf 'FlatVertex\tvertex\t%s\nFlatFragment\tfragment\t%s\tUNUSED=1\n' \
  "$HERE/flat.vert" "$HERE/flat.frag" > "$OUT/entries.tsv"
"$BIN" --out="$OUT/flat.scnc" --entries="$OUT/entries.tsv"
[ "$(head -c 4 "$OUT/flat.scnc")" = "SCNC" ]
# The description is text, so what it should say can be looked for.
grep -aq '"name":"FlatVertex"' "$OUT/flat.scnc"
grep -aq '"name":"FrameInfo"' "$OUT/flat.scnc"
grep -aq '"kind":"2d"' "$OUT/flat.scnc"
grep -aq '_impeller_y_flip' "$OUT/flat.scnc"
# A shader that does not compile fails the run and says why.
printf 'void main() { undeclared = 1.0; }\n' > "$OUT/bad.frag"
printf 'Bad\tfragment\t%s\n' "$OUT/bad.frag" > "$OUT/bad.tsv"
if "$BIN" --out="$OUT/bad.scnc" --entries="$OUT/bad.tsv" 2> "$OUT/bad.log"; then
  echo "smoke.sh: a bad shader compiled" >&2
  exit 1
fi
grep -q "undeclared" "$OUT/bad.log"
echo "scenec smoke test passed"
